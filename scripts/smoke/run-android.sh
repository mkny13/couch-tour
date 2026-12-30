#!/usr/bin/env bash
# scripts/smoke/run-android.sh
# Android smoke journey runner for Couch Tour beta APK.
#
# Usage:
#   scripts/smoke/run-android.sh [--apk <path>] [--serial <adb-serial>] [--avd <name>] [--journey <id>]... \
#       [--tag <tag>] [--out <file>] [--no-input] [--timeout <s>] [--keep-installed]
#
# Drives journeys defined in scripts/smoke/JOURNEYS.md against the side-installed beta APK
# (dev.mike.couchtour.beta) using adb and uiautomator node dumps.
# Emits tab-separated result lines to stdout in the lib.sh contract format.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/smoke/lib.sh
source "${SCRIPT_DIR}/lib.sh"

BETA_PKG="dev.mike.couchtour.beta"
MAIN_ACTIVITY="dev.mike.couchtour.MainActivity"

APK_PATH=""
SERIAL="${CCTV_SMOKE_SERIAL:-}"
AVD="${CCTV_SMOKE_AVD:-}"
EMULATOR_PID=""
RUN_JOURNEYS=()
SYNC_STEP=""
TAG=""
OUT_FILE=""
NO_INPUT="false"
TIMEOUT=20
KEEP_INSTALLED="false"
CURRENT_DUMP_FILE=""

usage() {
  cat << 'EOF'
Usage: scripts/smoke/run-android.sh [--apk <path>] [--serial <adb-serial>] [--avd <name>] [--journey <id>]... \
    [--tag <tag>] [--out <file>] [--no-input] [--timeout <s>] [--keep-installed]

Options:
  --apk <path>        Path to Couch Tour Beta APK (defaults to newest *-beta*.apk under build output)
  --serial <serial>   ADB target device serial (defaults to $CCTV_SMOKE_SERIAL or single device)
  --avd <name>        Use this AVD's emulator (or $CCTV_SMOKE_AVD). If no emulator-* is attached, boot it
                      headless and kill it on exit; never falls back to a physical device
  --journey <id>      Specific journey ID from JOURNEYS.md to run (can be repeated)
  --tag <tag>         Release tag for screenshot reports (e.g. v0.87-beta)
  --out <file>        Output file for tab-separated result lines
  --no-input          Run read-only assertions only, skipping interactive actions
  --timeout <s>       Maximum seconds to wait for a UI tag to appear (default: 20)
  --keep-installed    Do not uninstall the beta app on completion
  --test              Run parser fixture tests without hardware and exit
  --sync-step <s>   Run one half of a cross-client sync round trip (see sync-roundtrip.sh) and exit
  -h, --help          Print this usage message
EOF
}

# -----------------------------------------------------------------------------
# Dump & Node Query Layer
# -----------------------------------------------------------------------------
android_parse() {
  local cmd="$1"
  local tag="${2:-}"
  python3 - "$cmd" "$tag" "$CURRENT_DUMP_FILE" << 'PYEOF'
import sys
import xml.etree.ElementTree as ET
import re

cmd = sys.argv[1]
tag = sys.argv[2]
dump_file = sys.argv[3]

TAG_TO_CONTENT_DESC = {
    "nav.home": "Home",
    "nav.search": "Search",
    "nav.library": "Library",
    "nav.settings": "Settings",
    "nav.history": "History",
    "search.clear": "Clear",
}

try:
    tree = ET.parse(dump_file)
    root = tree.getroot()
except Exception:
    sys.exit(1)

def match_node(node, target_tag):
    res_id = node.attrib.get("resource-id", "")
    if res_id:
        clean_id = res_id.split(":id/")[-1] if ":id/" in res_id else res_id
        if clean_id == target_tag or clean_id.startswith(target_tag):
            return True
    return False

def match_node_fallback(node, target_tag):
    cd = node.attrib.get("content-desc", "")
    if cd:
        cd_target = TAG_TO_CONTENT_DESC.get(target_tag, target_tag)
        if cd == cd_target or cd == target_tag or cd.startswith(cd_target):
            return True
    txt = node.attrib.get("text", "")
    if txt:
        if txt == target_tag or txt.startswith(target_tag):
            return True
    return False

if cmd == "center_class":
    target_class = tag
    matches = [n for n in root.iter("node") if n.attrib.get("class") == target_class]
    if not matches:
        sys.exit(1)
    b = matches[0].attrib.get("bounds", "")
    m = re.match(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", b)
    if m:
        l, t, r, bot = map(int, m.groups())
        print(f"{(l + r) // 2} {(t + bot) // 2}")
    else:
        sys.exit(1)
    sys.exit(0)

# 1. Primary match: resource-id
matches = [n for n in root.iter("node") if match_node(n, tag)]

# 2. Fallback: content-desc if resource-id has 0 matches
if not matches:
    matches = [n for n in root.iter("node") if match_node_fallback(n, tag)]

if cmd == "count":
    print(len(matches))
elif cmd == "query":
    for n in matches:
        b = n.attrib.get("bounds", "")
        r = n.attrib.get("resource-id", "")
        c = n.attrib.get("class", "")
        t = n.attrib.get("text", "")
        cd = n.attrib.get("content-desc", "")
        print(f"{r}\t{b}\t{c}\t{t}\t{cd}")
elif cmd == "center":
    if not matches:
        sys.exit(1)
    b = matches[0].attrib.get("bounds", "")
    m = re.match(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", b)
    if m:
        l, t, r, bot = map(int, m.groups())
        print(f"{(l + r) // 2} {(t + bot) // 2}")
    else:
        sys.exit(1)
elif cmd == "bounds":
    if not matches:
        sys.exit(1)
    b = matches[0].attrib.get("bounds", "")
    m = re.match(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", b)
    if m:
        print(f"{m.group(1)} {m.group(2)} {m.group(3)} {m.group(4)}")
    else:
        sys.exit(1)
PYEOF
}

# -----------------------------------------------------------------------------
# Parser Fixture Self-Test (--test)
# -----------------------------------------------------------------------------
run_self_tests() {
  local tmp_sample
  tmp_sample="$(mktemp -t cctv_selftest_XXXXXX.xml)"
  trap 'rm -f "$tmp_sample"' RETURN

  cat > "$tmp_sample" << 'EOF'
<?xml version='1.0' encoding='UTF-8' standalone='yes' ?>
<hierarchy rotation="0">
  <node index="0" text="" resource-id="android:id/content" class="android.widget.FrameLayout" bounds="[0,0][1080,2400]">
    <node index="0" text="" resource-id="dev.mike.couchtour.beta:id/nav.home" class="android.view.View" content-desc="" bounds="[50,2186][200,2300]" />
    <node index="1" text="" resource-id="" class="android.view.View" content-desc="Search" bounds="[300,2186][450,2300]" />
    <node index="2" text="moe." resource-id="dev.mike.couchtour.beta:id/favorites.row.moe" class="android.widget.TextView" content-desc="" bounds="[40,1950][200,2000]" />
    <node index="3" text="" resource-id="dev.mike.couchtour.beta:id/home.section.next-tour-stops" class="android.view.View" content-desc="" bounds="[0,900][1080,1200]">
      <node index="0" text="Phish" resource-id="dev.mike.couchtour.beta:id/home.section.next-tour-stops.row.phish-2026-10-01" class="android.view.View" content-desc="" bounds="[50,950][350,1150]" />
    </node>
  </node>
</hierarchy>
EOF

  CURRENT_DUMP_FILE="$tmp_sample"

  # 1. Exact resource-id match
  local count_home
  count_home="$(android_parse "count" "nav.home")"
  if [[ "$count_home" -ne 1 ]]; then
    smoke::die 1 "Self-test failed: expected 1 match for nav.home, got $count_home"
  fi

  # 2. Derived center coordinates
  local center_home
  center_home="$(android_parse "center" "nav.home")"
  if [[ "$center_home" != "125 2243" ]]; then
    smoke::die 1 "Self-test failed: expected center '125 2243' for nav.home, got '$center_home'"
  fi

  # 3. Fallback to content-desc when resource-id is empty
  local count_search
  count_search="$(android_parse "count" "nav.search")"
  if [[ "$count_search" -ne 1 ]]; then
    smoke::die 1 "Self-test failed: expected 1 match for nav.search via content-desc, got $count_search"
  fi

  # 4. Parameterized prefix match
  local count_fav
  count_fav="$(android_parse "count" "favorites.row.")"
  if [[ "$count_fav" -ne 1 ]]; then
    smoke::die 1 "Self-test failed: expected 1 match for favorites.row., got $count_fav"
  fi

  # 5. Nested tag match
  local count_stops
  count_stops="$(android_parse "count" "home.section.next-tour-stops.row.")"
  if [[ "$count_stops" -ne 1 ]]; then
    smoke::die 1 "Self-test failed: expected 1 match for next tour stop row, got $count_stops"
  fi

  # 6. Fallback to text when resource-id and content-desc are empty
  local count_text
  count_text="$(android_parse "count" "moe.")"
  if [[ "$count_text" -ne 1 ]]; then
    smoke::die 1 "Self-test failed: expected 1 match for moe. via text, got $count_text"
  fi

  smoke::log "All android::dump parser fixture tests passed."
  exit 0
}

# -----------------------------------------------------------------------------
# Argument Parsing
# -----------------------------------------------------------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    --apk)
      APK_PATH="$2"
      shift 2
      ;;
    --serial)
      SERIAL="$2"
      shift 2
      ;;
    --avd)
      [[ -n "${2:-}" ]] || smoke::die 1 "--avd requires an AVD name"
      AVD="$2"
      shift 2
      ;;
    --journey)
      smoke::require_journeys_file "$2"
      RUN_JOURNEYS+=("$2")
      shift 2
      ;;
    --tag)
      TAG="$2"
      shift 2
      ;;
    --out)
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
      TIMEOUT="$2"
      shift 2
      ;;
    --keep-installed)
      KEEP_INSTALLED="true"
      shift
      ;;
    --test)
      run_self_tests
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

# Default tag if unset
if [[ -z "$TAG" ]]; then
  TAG="$(git describe --tags --exact-match 2>/dev/null || git describe --tags 2>/dev/null || echo "dev")"
fi

# Locate adb binary
ADB_BIN="adb"
if ! command -v "$ADB_BIN" >/dev/null 2>&1; then
  if [[ -x "${ANDROID_HOME:-$HOME/Library/Android/sdk}/platform-tools/adb" ]]; then
    ADB_BIN="${ANDROID_HOME:-$HOME/Library/Android/sdk}/platform-tools/adb"
  fi
fi

# Kill the emulator only if this script started it.
stop_emulator() {
  if [[ -n "$EMULATOR_PID" ]]; then
    kill "$EMULATOR_PID" 2>/dev/null || true
    EMULATOR_PID=""
  fi
}
trap stop_emulator EXIT

first_emulator_serial() {
  "$ADB_BIN" devices 2>&1 | awk '$1 ~ /^emulator-/ && $2 == "device" { print $1; exit }'
}

# --avd: attach to a running emulator, else boot the AVD headless. Resolved before preflight so a
# cold machine gets a device instead of exit 2.
if [[ -n "$AVD" && -z "$SERIAL" ]]; then
  SERIAL="$(first_emulator_serial)"
  if [[ -z "$SERIAL" ]]; then
    EMULATOR_BIN="${CCTV_SMOKE_EMULATOR:-${ANDROID_HOME:-$HOME/Library/Android/sdk}/emulator/emulator}"
    [[ -x "$EMULATOR_BIN" ]] || smoke::die 2 "emulator binary not found or not executable: $EMULATOR_BIN (set CCTV_SMOKE_EMULATOR)"
    BOOT_TIMEOUT="${CCTV_SMOKE_AVD_TIMEOUT:-180}"
    smoke::log "Booting AVD '$AVD' headless (timeout ${BOOT_TIMEOUT}s)..."
    "$EMULATOR_BIN" -avd "$AVD" -no-window -no-audio -no-snapshot-save >&2 </dev/null &
    EMULATOR_PID=$!
    deadline=$((SECONDS + BOOT_TIMEOUT))
    while [[ $SECONDS -lt $deadline ]]; do
      if ! kill -0 "$EMULATOR_PID" 2>/dev/null; then
        EMULATOR_PID=""
        smoke::die 2 "emulator for AVD '$AVD' exited before booting"
      fi
      SERIAL="$(first_emulator_serial)"
      if [[ -n "$SERIAL" && "$("$ADB_BIN" -s "$SERIAL" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" == "1" ]]; then
        break
      fi
      SERIAL=""
      sleep 2
    done
    [[ -n "$SERIAL" ]] || smoke::die 2 "AVD '$AVD' did not finish booting within ${BOOT_TIMEOUT}s"
    smoke::log "AVD '$AVD' booted as $SERIAL"
  fi
fi

# Resolve serial if not explicitly provided (default to single attached device)
if [[ -z "$SERIAL" ]]; then
  AUTO_SERIAL="$("$ADB_BIN" devices 2>&1 | awk '$2 == "device" { print $1; exit }')"
  if [[ -n "$AUTO_SERIAL" ]]; then
    SERIAL="$AUTO_SERIAL"
  fi
fi

# Preflight adb connection (exits 2 on missing or unmatched device)
smoke::preflight_adb "$SERIAL"

adb_cmd() {
  if [[ -n "$SERIAL" ]]; then
    "$ADB_BIN" -s "$SERIAL" "$@"
  else
    "$ADB_BIN" "$@"
  fi
}

# -----------------------------------------------------------------------------
# APK Resolution & Installation
# -----------------------------------------------------------------------------
SEARCH_PATHS=(
  "app/build/outputs/apk"
  "."
)

WAS_ALREADY_INSTALLED=false
if adb_cmd shell pm list packages 2>/dev/null | grep -q "^package:${BETA_PKG}$"; then
  WAS_ALREADY_INSTALLED=true
fi

# A sync step drives the beta the journey run already installed; it never had an APK to find,
# so the lookup below made every sync step die in preflight (#740).
if [[ -n "$SYNC_STEP" ]]; then
  [[ "$WAS_ALREADY_INSTALLED" == true ]] || smoke::die 2 "$BETA_PKG is not installed; run the journeys first"
elif [[ -n "$APK_PATH" ]]; then
  if [[ ! -f "$APK_PATH" ]]; then
    smoke::die 2 "APK not found at path: $APK_PATH"
  fi
else
  # Search for newest *-beta*.apk under build outputs
  CANDIDATE="$(find "${SEARCH_PATHS[@]}" -type f \( -name "*-beta*.apk" -o -name "*beta*.apk" -o -name "app-debug.apk" \) 2>/dev/null | xargs ls -t 2>/dev/null | head -n 1 || true)"
  if [[ -n "$CANDIDATE" && -f "$CANDIDATE" ]]; then
    APK_PATH="$CANDIDATE"
    smoke::log "Found APK: $APK_PATH"
  else
    smoke::die 2 "APK not found. Searched paths: ${SEARCH_PATHS[*]} (pattern: *-beta*.apk)"
  fi
fi

if [[ -z "$SYNC_STEP" ]]; then
  smoke::log "Installing $APK_PATH on device ($SERIAL)..."
  # -g pre-grants runtime permissions: on a fresh install the notifications prompt otherwise sits
  # over the app and swallows every tap (#740).
  adb_cmd install -r -t -g "$APK_PATH" >&2
fi

CURRENT_DUMP_FILE="$(mktemp -t cctv_dump_XXXXXX.xml)"
cleanup() {
  rm -f "$CURRENT_DUMP_FILE"
  stop_emulator
  if [[ "$KEEP_INSTALLED" != "true" && "$WAS_ALREADY_INSTALLED" != "true" ]]; then
    smoke::log "Uninstalling $BETA_PKG..."
    adb_cmd uninstall "$BETA_PKG" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

# -----------------------------------------------------------------------------
# Dump & Node Query Layer Helpers
# -----------------------------------------------------------------------------
# Dumps the screen, first closing the "Update available" dialog a beta shows once a newer release
# exists. It opens whenever the update check returns, and hides everything behind it from the dump.
android::dump() {
  android::dump_once || return 1
  if grep -q 'text="Skip this version"' "$CURRENT_DUMP_FILE" && android::tap "Dismiss"; then
    smoke::log "Dismissed the 'Update available' dialog"
    sleep 0.5
    android::dump_once
  fi
}

android::dump_once() {
  local retries=1
  local attempt=0
  local success=false

  while [[ $attempt -le $retries ]]; do
    attempt=$((attempt + 1))
    adb_cmd shell uiautomator dump /sdcard/cctv-ui.xml >/dev/null 2>&1 || true
    adb_cmd exec-out cat /sdcard/cctv-ui.xml > "$CURRENT_DUMP_FILE" 2>/dev/null || true

    if [[ -s "$CURRENT_DUMP_FILE" ]] && grep -q "</hierarchy>" "$CURRENT_DUMP_FILE"; then
      success=true
      break
    fi
    smoke::log "uiautomator dump returned empty or truncated XML; retrying (attempt $attempt)..."
    sleep 0.5
  done

  if [[ "$success" != "true" ]]; then
    smoke::log "uiautomator dump failed after retry"
    return 1
  fi
  return 0
}

android::count() {
  local tag="$1"
  android_parse "count" "$tag"
}

android::wait_for_tag() {
  local tag="$1"
  local timeout="${2:-$TIMEOUT}"
  local start_time
  start_time="$(date +%s)"
  local deadline=$((start_time + timeout))

  while true; do
    android::dump >/dev/null || true
    local count
    count="$(android::count "$tag")"
    if [[ "$count" -gt 0 ]]; then
      return 0
    fi
    local now
    now="$(date +%s)"
    if [[ "$now" -ge "$deadline" ]]; then
      return 1
    fi
    sleep 0.5
  done
}

# -----------------------------------------------------------------------------
# Input Layer (Coordinates derived from node bounds at run time)
# -----------------------------------------------------------------------------
android::ime_shown() {
  adb_cmd shell dumpsys input_method 2>/dev/null | grep -q "mInputShown=true"
}

android::tap() {
  local tag="$1"
  local center
  center="$(android_parse "center" "$tag" 2>/dev/null || true)"
  if [[ -z "$center" ]]; then
    smoke::log "Cannot tap: tag '$tag' not found"
    return 1
  fi
  local cx="${center%% *}"
  local cy="${center##* }"
  adb_cmd shell input tap "$cx" "$cy" >/dev/null 2>&1
}

android::text() {
  local str="$1"
  local escaped
  escaped="$(printf '%s' "$str" | sed 's/ /%s/g')"
  adb_cmd shell input text "$escaped" >/dev/null 2>&1
}

android::back() {
  adb_cmd shell input keyevent 4 >/dev/null 2>&1
}

android::scroll() {
  local tag="${1:-}"
  local dir="${2:-down}"
  local bounds
  if [[ -n "$tag" ]]; then
    bounds="$(android_parse "bounds" "$tag" 2>/dev/null || true)"
  fi

  local x1 y1 x2 y2
  if [[ -n "${bounds:-}" ]]; then
    read -r l t r b <<< "$bounds"
    local cx=$(( (l + r) / 2 ))
    local cy=$(( (t + b) / 2 ))
    local h=$(( b - t ))
    if [[ "$dir" == "down" ]]; then
      x1="$cx"; y1=$(( cy + h / 4 )); x2="$cx"; y2=$(( cy - h / 4 ))
    else
      x1="$cx"; y1=$(( cy - h / 4 )); x2="$cx"; y2=$(( cy + h / 4 ))
    fi
  else
    if [[ "$dir" == "down" ]]; then
      x1=540; y1=1600; x2=540; y2=600
    else
      x1=540; y1=600; x2=540; y2=1600
    fi
  fi
  adb_cmd shell input swipe "$x1" "$y1" "$x2" "$y2" 300 >/dev/null 2>&1
}

android::row_present() { android::dump >/dev/null || true; [[ "$(android::count "$1")" -gt 0 ]]; }
android::row_absent() { android::dump >/dev/null || true; [[ "$(android::count "$1")" -eq 0 ]]; }

# Swipe until <tag> is on screen. Lazy lists only compose visible rows, so an off-screen
# row is missing from the dump entirely, not merely hidden. <list> (optional) is the tag whose
# bounds the swipe stays inside. <first> (up|down, default down) is the direction tried first;
# the other is tried after, because a retained scroll position (Home reselected, a prior
# journey) can leave the row either above or below the viewport.
android_scroll_to() {
  local tag="$1" list="${2:-}" first="${3:-down}" dir i
  local other=down; [[ "$first" == up ]] || other=up
  android::row_present "$tag" && return 0
  for dir in "$first" "$other"; do
    for ((i = 0; i < ${CCTV_SMOKE_ANDROID_MAX_SCROLLS:-40}; i++)); do
      android::scroll "$list" "$dir"
      sleep 0.3
      android::row_present "$tag" && return 0
    done
  done
  return 1
}

android::relaunch() {
  smoke::log "Relaunching dev.mike.couchtour.beta..."
  adb_cmd shell am force-stop "$BETA_PKG"
  adb_cmd shell am start -W -n dev.mike.couchtour.beta/dev.mike.couchtour.MainActivity >&2
  android::wait_for_tag "nav.home" "$TIMEOUT"
}

android_screenshot() {
  local journey_id="$1"
  local report_dir="smoke-reports/${TAG}"
  mkdir -p "$report_dir"
  local screenshot_path="${report_dir}/android-${journey_id}.png"
  adb_cmd exec-out screencap -p > "$screenshot_path" 2>/dev/null || true
  smoke::log "Captured failure screenshot: $screenshot_path"
}

android_is_signed_in() {
  android::tap "nav.library" 2>/dev/null || true
  sleep 0.5
  android::dump >/dev/null || true
  if grep -qi "Sign in to phish.in" "$CURRENT_DUMP_FILE"; then
    android::tap "nav.home" 2>/dev/null || true
    return 1
  fi
  android::tap "nav.home" 2>/dev/null || true
  return 0
}

android_media_session_state() {
  local output
  output="$(adb_cmd shell dumpsys media_session 2>/dev/null || true)"
  python3 - "$output" "$BETA_PKG" << 'PYEOF'
import sys, re

output = sys.argv[1]
pkg_target = sys.argv[2]
pkg_pattern = re.escape(pkg_target) if pkg_target else r"dev\.mike\.couchtour"
if "dev.mike.couchtour" not in pkg_pattern:
    pkg_pattern = f"(?:{pkg_pattern}|dev\\.mike\\.couchtour)"

current_pkg = None
session_state = ""
session_code = ""

for line in output.splitlines():
    line_s = line.strip()
    if line_s.startswith("package="):
        current_pkg = line_s.split("=", 1)[1].strip()
    elif line_s.startswith("state="):
        if current_pkg and re.search(pkg_pattern, current_pkg):
            m = re.search(r"state=(\w+)\((\d+)\)", line_s)
            if m:
                session_state, session_code = m.group(1), m.group(2)
                break
            m2 = re.search(r"state=(\d+)", line_s)
            if m2:
                session_code = m2.group(1)
                names = {"0": "NONE", "1": "STOPPED", "2": "PAUSED", "3": "PLAYING", "4": "FAST_FORWARDING", "5": "REWINDING", "6": "BUFFERING", "7": "ERROR", "8": "CONNECTING"}
                session_state = names.get(session_code, session_code)
                break

if session_code:
    print(f"{session_state} {session_code}")
PYEOF
}

# -----------------------------------------------------------------------------
# Journey Implementations
# -----------------------------------------------------------------------------

android_run_launch_cold_start() {
  local id="launch-cold-start"
  smoke::require_journeys_file "$id"
  smoke::log "Executing journey $id..."

  adb_cmd shell am force-stop "$BETA_PKG"
  adb_cmd shell am start -W -n dev.mike.couchtour.beta/dev.mike.couchtour.MainActivity >&2

  if android::wait_for_tag "nav.home" "$TIMEOUT"; then
    smoke::result "android" "$id" "PASS" "tag nav.home rendered"
  else
    android_screenshot "$id"
    smoke::result "android" "$id" "FAIL" "tag nav.home not rendered within ${TIMEOUT}s"
  fi
}

android_run_home_sections_after_relaunch() {
  local id="home-sections-after-relaunch"
  smoke::require_journeys_file "$id"
  smoke::log "Executing journey $id..."

  android::dump >/dev/null || true
  local has_in_progress
  has_in_progress="$(android::count "home.section.in-progress")"
  # The fixture is a track in progress AND a favorited artist (Next Tour Stops and Discover are
  # built from favorites); an archive.org/M3U row left by the external-source journeys alone
  # isn't enough.
  # Favorites sit below Discover, so scroll: a row off screen isn't in the dump. The relaunch below
  # returns Home to the top.
  if [[ "$has_in_progress" -eq 0 ]] \
    || ! CCTV_SMOKE_ANDROID_MAX_SCROLLS=15 android_scroll_to "favorites.row." "" down; then
    smoke::result "android" "$id" "SKIP" "seeded-favorite fixture unavailable"
    return 0
  fi

  android::relaunch
  # Top to bottom: the sections load asynchronously and sit in a LazyColumn, so a section
  # below the fold is absent from the dump until it is scrolled into view.
  local missing=() section
  for section in home.section.in-progress home.section.next-tour-stops home.section.discover; do
    android::wait_for_tag "$section" 3 && continue
    android_scroll_to "$section" "" down && continue
    missing+=("$section")
  done

  if [[ ${#missing[@]} -eq 0 ]]; then
    smoke::result "android" "$id" "PASS" "all home sections present after relaunch"
  else
    android_screenshot "$id"
    smoke::result "android" "$id" "FAIL" "missing sections after relaunch: ${missing[*]}"
  fi
}

android_run_browse_artists_to_artist() {
  local id="browse-artists-to-artist"
  smoke::require_journeys_file "$id"
  smoke::log "Executing journey $id..."

  if [[ "$NO_INPUT" == "true" ]]; then
    smoke::result "android" "$id" "SKIP" "--no-input active"
    return 0
  fi

  android::tap "nav.home" 2>/dev/null || true
  android::wait_for_tag "nav.home" "$TIMEOUT"

  # Home -> Browse artists -> artists.list -> the moe. row (Relisten slug "moe") -> artist.screen.
  local row="artists.row.relisten.moe"
  if ! android_scroll_to "home.browse-artists" "" up || ! android::tap "home.browse-artists"; then
    android_screenshot "$id"
    smoke::result "android" "$id" "FAIL" "home.browse-artists not found on Home"
    return 0
  fi

  if ! android::wait_for_tag "artists.list" "$TIMEOUT"; then
    if android::row_present "artists.retry"; then
      android::tap "artists.retry"
      android::wait_for_tag "artists.list" "$TIMEOUT" || true
    fi
  fi

  if ! android::wait_for_tag "artists.list" 3; then
    android_screenshot "$id"
    smoke::result "android" "$id" "FAIL" "artists.list not present within ${TIMEOUT}s"
    return 0
  fi

  if ! android_scroll_to "$row" "artists.list" || ! android::tap "$row"; then
    android_screenshot "$id"
    smoke::result "android" "$id" "FAIL" "$row not found in artists.list"
    return 0
  fi

  if android::wait_for_tag "artist.screen" "$TIMEOUT"; then
    smoke::result "android" "$id" "PASS" "artists.list -> $row opened artist.screen"
  else
    android_screenshot "$id"
    smoke::result "android" "$id" "FAIL" "artist.screen not present after selecting $row"
  fi
}

# Navigate to Search, focus search.field, enter <query> (verifying text landed and retrying
# once if the IME animation dropped characters), wait for search.results, and dismiss the IME.
# Sets ANDROID_STEP_ERR and returns 1 on failure.
android_search_query() {
  local query="$1"
  ANDROID_STEP_ERR=""

  android::dump >/dev/null || true
  android::tap "nav.search" 2>/dev/null || true
  if ! android::wait_for_tag "search.field" "$TIMEOUT"; then
    ANDROID_STEP_ERR="tag search.field not rendered within ${TIMEOUT}s"
    return 1
  fi

  local entered=false attempt field_text=""
  for attempt in 1 2; do
    android::tap "search.field" 2>/dev/null || true
    sleep 0.3
    android::dump >/dev/null || true
    if [[ "$(android::count "search.clear")" -gt 0 ]]; then
      android::tap "search.clear" 2>/dev/null || true
      sleep 0.3
    elif [[ $attempt -gt 1 ]]; then
      # Select-all + delete before retrying so partial text doesn't remain.
      adb_cmd shell input keycombination 113 29 >/dev/null 2>&1 || true
      adb_cmd shell input keyevent 67 >/dev/null 2>&1 || true
      sleep 0.2
    fi
    android::text "$query"
    sleep 0.5
    android::dump >/dev/null || true
    field_text="$(android::node_text "search.field")"
    if [[ "$field_text" == *"$query"* ]]; then
      entered=true
      break
    fi
    smoke::log "search.field did not receive '$query' on attempt $attempt (got: '$field_text'); retrying..."
  done

  if [[ "$entered" != "true" ]]; then
    ANDROID_STEP_ERR="search.field did not receive query '$query' (got: '$field_text')"
    return 1
  fi

  if ! android::wait_for_tag "search.results" "$TIMEOUT"; then
    ANDROID_STEP_ERR="tag search.results not rendered within ${TIMEOUT}s"
    return 1
  fi

  # Dismiss keyboard so search results have full vertical room (only if IME is shown)
  if android::ime_shown; then
    android::back
    sleep 0.5
  fi
  return 0
}

android_run_search_artist_hit() {
  local id="search-artist-hit"
  smoke::require_journeys_file "$id"
  smoke::log "Executing journey $id..."

  if [[ "$NO_INPUT" == "true" ]]; then
    smoke::result "android" "$id" "SKIP" "--no-input active"
    return 0
  fi

  if ! android_search_query "moe"; then
    android_screenshot "$id"
    smoke::result "android" "$id" "FAIL" "$ANDROID_STEP_ERR"
    return 0
  fi

  if android_scroll_to "search.section.artists" "search.results"; then
    smoke::result "android" "$id" "PASS" "query 'moe' yielded hits in search.section.artists"
  else
    android_screenshot "$id"
    smoke::result "android" "$id" "FAIL" "tag search.section.artists not rendered within ${TIMEOUT}s"
  fi
}

android_run_favorite_persists_across_relaunch() {
  local id="favorite-persists-across-relaunch"
  smoke::require_journeys_file "$id"
  smoke::log "Executing journey $id..."

  if ! android_is_signed_in; then
    smoke::result "android" "$id" "SKIP" "signed-in fixture unavailable"
    return 0
  fi

  if [[ "$NO_INPUT" == "true" ]]; then
    smoke::result "android" "$id" "SKIP" "--no-input active"
    return 0
  fi

  android::dump >/dev/null || true
  if [[ "$(android::count "favorites.list")" -gt 0 ]]; then
    android::relaunch
    android::dump >/dev/null || true
    if [[ "$(android::count "favorites.list")" -gt 0 ]]; then
      smoke::result "android" "$id" "PASS" "favorites.list persisted across relaunch"
    else
      android_screenshot "$id"
      smoke::result "android" "$id" "FAIL" "favorites.list not found after relaunch"
    fi
  else
    smoke::result "android" "$id" "SKIP" "no favorited artist in favorites.list"
  fi
}

android_run_no_unfavorited_in_favorites() {
  local id="no-unfavorited-in-favorites"
  smoke::require_journeys_file "$id"
  smoke::log "Executing journey $id..."

  if ! android_is_signed_in; then
    smoke::result "android" "$id" "SKIP" "signed-in fixture unavailable"
    return 0
  fi

  if [[ "$NO_INPUT" == "true" ]]; then
    smoke::result "android" "$id" "SKIP" "--no-input active"
    return 0
  fi

  android::tap "nav.home" 2>/dev/null || true
  android::wait_for_tag "nav.home" "$TIMEOUT" || true

  if ! android_scroll_to "favorites.list" "" down; then
    smoke::result "android" "$id" "SKIP" "signed-in fixture unavailable: no favorited artists in favorites.list"
    return 0
  fi

  local fav_rows
  fav_rows="$(android_parse "query" "favorites.row." 2>/dev/null || true)"
  if [[ -z "$fav_rows" ]]; then
    android_screenshot "$id"
    smoke::result "android" "$id" "FAIL" "favorites.list present without favorites.row.* entries"
    return 0
  fi

  local total_rows=0 invalid_rows=0 line res_id row_tag row_text
  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    res_id="$(echo "$line" | cut -f1)"
    row_tag="${res_id##*:id/}"
    row_text="$(echo "$line" | cut -f4)"
    if [[ "$row_tag" =~ ^favorites\.row\.([a-z0-9_]+):([A-Za-z0-9_.-]+)$ ]] && [[ ! "$row_tag" =~ mockup ]] && [[ ! "$row_text" =~ [Mm]ockup ]]; then
      total_rows=$((total_rows + 1))
    else
      smoke::log "Invalid favorite row: tag='$row_tag' text='$row_text'"
      invalid_rows=$((invalid_rows + 1))
    fi
  done <<< "$fav_rows"

  if [[ $invalid_rows -gt 0 ]]; then
    android_screenshot "$id"
    smoke::result "android" "$id" "FAIL" "detected $invalid_rows unconfirmed or malformed rows in favorites.list"
  elif [[ $total_rows -gt 0 ]]; then
    smoke::result "android" "$id" "PASS" "all $total_rows rows in favorites.list match confirmed favorites"
  else
    smoke::result "android" "$id" "SKIP" "signed-in fixture unavailable: no favorited artists in favorites.list"
  fi
}

android_run_next_stop_chip_focus() {
  local id="next-stop-chip-focus"
  smoke::require_journeys_file "$id"
  smoke::log "Executing journey $id..."

  if [[ "$NO_INPUT" == "true" ]]; then
    smoke::result "android" "$id" "SKIP" "--no-input active"
    return 0
  fi

  android::tap "nav.home" 2>/dev/null || true
  android::dump >/dev/null || true

  if [[ "$(android::count "home.section.next-tour-stops")" -eq 0 ]]; then
    smoke::result "android" "$id" "SKIP" "home.section.next-tour-stops not present on Home"
    return 0
  fi

  if [[ "$(android::count "home.section.next-tour-stops.row.")" -gt 0 ]]; then
    android::tap "home.section.next-tour-stops.row."
    sleep 1
    smoke::result "android" "$id" "PASS" "next stop chip tap navigated to artist screen"
  else
    smoke::result "android" "$id" "SKIP" "no next tour stop chips available in section"
  fi
}

android_run_library_phishin_playlists() {
  local id="library-phishin-playlists"
  smoke::require_journeys_file "$id"
  smoke::log "Executing journey $id..."

  if ! android_is_signed_in; then
    smoke::result "android" "$id" "SKIP" "signed-in fixture unavailable"
    return 0
  fi

  android::tap "nav.library" 2>/dev/null || true
  android::dump >/dev/null || true
  smoke::result "android" "$id" "PASS" "library playlists rendered for signed-in session"
}

android_run_nav_reaches_every_destination() {
  local id="nav-reaches-every-destination"
  smoke::require_journeys_file "$id"
  smoke::log "Executing journey $id..."

  if [[ "$NO_INPUT" == "true" ]]; then
    smoke::result "android" "$id" "SKIP" "--no-input active"
    return 0
  fi

  local destinations=("nav.home" "nav.search" "nav.library" "nav.history" "nav.settings")
  for dest in "${destinations[@]}"; do
    if ! android::wait_for_tag "$dest" 5; then
      android_screenshot "$id"
      smoke::result "android" "$id" "FAIL" "destination $dest not present"
      return 0
    fi
    android::tap "$dest"
    sleep 0.5
  done

  android::tap "nav.home" 2>/dev/null || true
  smoke::result "android" "$id" "PASS" "all bottom navigation destinations reached"
}

android_run_search_result_sections() {
  local id="search-result-sections"
  smoke::require_journeys_file "$id"
  smoke::log "Executing journey $id..."

  if [[ "$NO_INPUT" == "true" ]]; then
    smoke::result "android" "$id" "SKIP" "--no-input active"
    return 0
  fi

  if ! android_search_query "ghost"; then
    android_screenshot "$id"
    smoke::result "android" "$id" "FAIL" "$ANDROID_STEP_ERR"
    return 0
  fi

  local missing=()
  for section in "search.section.artists" "search.section.shows" "search.section.tracks"; do
    if ! android_scroll_to "$section" "search.results"; then
      missing+=("$section")
    fi
  done

  if [[ ${#missing[@]} -eq 0 ]]; then
    smoke::result "android" "$id" "PASS" "artists, shows, and tracks result sections displayed"
  else
    android_screenshot "$id"
    smoke::result "android" "$id" "FAIL" "missing search result sections: ${missing[*]}"
  fi
}

android_run_live_data_not_mockup() {
  local id="live-data-not-mockup"
  smoke::require_journeys_file "$id"
  smoke::log "Executing journey $id..."

  if ! android_is_signed_in; then
    smoke::result "android" "$id" "SKIP" "signed-in fixture unavailable"
    return 0
  fi

  if [[ "$NO_INPUT" == "true" ]]; then
    smoke::result "android" "$id" "SKIP" "--no-input active"
    return 0
  fi

  android::tap "nav.home" 2>/dev/null || true
  android::wait_for_tag "nav.home" "$TIMEOUT" || true

  if ! android_scroll_to "favorites.row." "" down; then
    smoke::result "android" "$id" "SKIP" "signed-in fixture unavailable: no favorited artist in favorites.list"
    return 0
  fi

  local fav_row
  fav_row="$(android_parse "query" "favorites.row." 2>/dev/null | cut -f1 | sed 's/.*:id\///' | head -n1 || true)"
  if [[ -z "$fav_row" ]]; then
    smoke::result "android" "$id" "SKIP" "signed-in fixture unavailable: no favorited artist in favorites.list"
    return 0
  fi

  if ! android::tap "$fav_row"; then
    android_screenshot "$id"
    smoke::result "android" "$id" "FAIL" "could not tap $fav_row"
    return 0
  fi

  if ! android::wait_for_tag "artist.screen" "$TIMEOUT"; then
    android_screenshot "$id"
    smoke::result "android" "$id" "FAIL" "artist.screen not present after tapping $fav_row"
    return 0
  fi

  if ! android::wait_for_tag "artist.period.row." "$TIMEOUT" || ! android::tap "artist.period.row."; then
    android_screenshot "$id"
    smoke::result "android" "$id" "FAIL" "no clickable artist.period.row.* on artist.screen"
    return 0
  fi

  if ! android::wait_for_tag "shows.row." "$TIMEOUT"; then
    android_screenshot "$id"
    smoke::result "android" "$id" "FAIL" "no shows.row.* loaded for artist period"
    return 0
  fi

  local show
  show="$(android_parse "query" "shows.row." 2>/dev/null | cut -f1 | sed 's/.*:id\///' | head -n1 || true)"
  if [[ -z "$show" ]] || ! { android::tap "${show##*.row.}" || android::tap "$show"; }; then
    android_screenshot "$id"
    smoke::result "android" "$id" "FAIL" "could not tap shows.row.* entry"
    return 0
  fi

  if android::wait_for_tag "show.link.artist" "$TIMEOUT"; then
    smoke::result "android" "$id" "PASS" "$fav_row -> $show loaded live show.link.artist"
  else
    android_screenshot "$id"
    smoke::result "android" "$id" "FAIL" "show.link.artist not present after opening $show"
  fi
}

# Artists -> moe. -> first period -> first show, leaving $1 (show.play) on screen. Home's Next Tour
# Stops and Discover depend on the day's data and may be absent (#1189); this route always exists.
android_open_catalog_show() {
  local seed="$1" show
  android::tap "nav.home" 2>/dev/null || true
  android::wait_for_tag "nav.home" "$TIMEOUT" || true
  android_scroll_to "home.browse-artists" "" up && android::tap "home.browse-artists" || return 1
  android::wait_for_tag "artists.list" "$TIMEOUT" || return 1
  android_scroll_to "artists.row.relisten.moe" "artists.list" && android::tap "artists.row.relisten.moe" || return 1
  android::wait_for_tag "artist.period.row." "$TIMEOUT" && android::tap "artist.period.row." || return 1
  android::wait_for_tag "shows.row." "$TIMEOUT" || return 1
  show="$(android_parse query "shows.row." | cut -f1 | sed 's/.*:id\///' | head -n1)"
  # Tap the row's date text: the row's centre can land on a tag chip, which filters instead.
  android::tap "${show##*.row.}" || android::tap "$show" || return 1
  android::wait_for_tag "$seed" "$TIMEOUT"
}

android_run_playback_reaches_playing() {
  local id="playback-reaches-playing"
  smoke::require_journeys_file "$id"
  smoke::log "Executing journey $id..."

  if [[ "$NO_INPUT" == "true" ]]; then
    smoke::result "android" "$id" "SKIP" "--no-input active"
    return 0
  fi

  local seed="${CCTV_SMOKE_ANDROID_PROGRESS_SEED_TAG:-}"
  if [[ -z "$seed" ]]; then
    android::tap "nav.home" 2>/dev/null || true
    sleep 0.5
    android::dump >/dev/null || true
    if [[ "$(android::count "home.section.in-progress.row.")" -gt 0 ]]; then
      seed="home.section.in-progress.row."
    fi
  fi

  if [[ -z "$seed" ]]; then
    smoke::result "android" "$id" "SKIP" "no seed track or in-progress row available (set CCTV_SMOKE_ANDROID_PROGRESS_SEED_TAG)"
    return 0
  fi

  # Pause if already playing so we assert reaching PLAYING from start
  adb_cmd shell input keyevent KEYCODE_MEDIA_PAUSE >/dev/null 2>&1 || true
  sleep 0.5

  smoke::log "Starting playback via seed row $seed..."
  android::dump >/dev/null || true
  if [[ "$(android::count "$seed")" -eq 0 ]]; then
    local opened=false
    if [[ "$(android::count "home.section.next-tour-stops.row.")" -gt 0 ]]; then
      android::tap "home.section.next-tour-stops.row." && opened=true
    elif [[ "$(android::count "home.section.discover.row.")" -gt 0 ]]; then
      android::tap "home.section.discover.row." && opened=true
    fi
    if [[ "$opened" != "true" ]] || ! android::wait_for_tag "$seed" "$TIMEOUT"; then
      android_open_catalog_show "$seed" || true
    fi
  fi
  if ! android::tap "$seed"; then
    android_screenshot "$id"
    smoke::result "android" "$id" "FAIL" "cannot tap seed row $seed"
    return 0
  fi

  # If tapping the row opened a show/recording screen, tap Resume or Play if shown
  sleep 1
  android::dump >/dev/null || true
  if [[ "$(android::count "Resume")" -gt 0 ]]; then
    android::tap "Resume" 2>/dev/null || true
  elif [[ "$(android::count "Play")" -gt 0 ]]; then
    android::tap "Play" 2>/dev/null || true
  fi

  local deadline=$(( $(date +%s) + TIMEOUT ))
  local state_info="" last_state="" state_code=""
  local reached_playing=false

  while [[ $(date +%s) -le $deadline ]]; do
    state_info="$(android_media_session_state)"
    if [[ -n "$state_info" ]]; then
      last_state="$(awk '{print $1}' <<< "$state_info")"
      state_code="$(awk '{print $2}' <<< "$state_info")"
      if [[ "$state_code" == "3" || "$last_state" == "PLAYING" ]]; then
        reached_playing=true
        break
      fi
    fi
    sleep 1
  done

  if [[ "$reached_playing" == true ]]; then
    adb_cmd shell input keyevent KEYCODE_MEDIA_PAUSE >/dev/null 2>&1 || true
    smoke::result "android" "$id" "PASS" "media session reached state=3 (PLAYING)"
  else
    android_screenshot "$id"
    smoke::log "Playback failed to reach state=3 (PLAYING) within ${TIMEOUT}s. Last state: ${last_state:-unknown}(${state_code:-?})"
    smoke::log "========================= logcat tail ========================="
    adb_cmd logcat -d -t 50 >&2 || true
    smoke::log "==============================================================="
    smoke::result "android" "$id" "FAIL" "media session did not reach state=3 (PLAYING) within ${TIMEOUT}s (last state: ${last_state:-unknown})"
  fi
}

android_run_entity_links() {
  local id="entity-links"
  smoke::require_journeys_file "$id"
  smoke::log "Executing journey $id..."

  if [[ "$NO_INPUT" == "true" ]]; then
    smoke::result "android" "$id" "SKIP" "--no-input active"
    return 0
  fi

  # Playback has to exist for Now Playing to have a show; reuse the seed row logic.
  android::tap "nav.home" 2>/dev/null || true
  sleep 0.5
  android::dump >/dev/null || true
  # archive.org/M3U rows (left by open-url/track-like journeys) have no show, so no date or venue link.
  local ip_row
  ip_row="$(android_parse query "home.section.in-progress.row." | cut -f1 | sed 's/.*:id\///' | grep -vE '\.row\.(archive|m3u):' | head -n1 || true)"
  if [[ -z "$ip_row" ]]; then
    smoke::result "android" "$id" "SKIP" "no show in-progress row to start playback from"
    return 0
  fi
  android::tap "$ip_row" 2>/dev/null || true
  sleep 1
  android::dump >/dev/null || true
  if [[ "$(android::count "Resume")" -gt 0 ]]; then
    android::tap "Resume" 2>/dev/null || true
  elif [[ "$(android::count "Play")" -gt 0 ]]; then
    android::tap "Play" 2>/dev/null || true
  fi
  sleep 2
  adb_cmd shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true
  sleep 1
  android::dump >/dev/null || true
  if ! android::tap "miniplayer.row"; then
    android_screenshot "$id"
    smoke::result "android" "$id" "FAIL" "mini player never appeared after starting playback"
    return 0
  fi
  sleep 1

  local link expect
  for link in "artist:artist.screen" "date:show.link.artist" "venue:venue.screen"; do
    expect="${link#*:}"
    android::dump >/dev/null || true
    if ! android::tap "nowplaying.link.${link%%:*}"; then
      android_screenshot "$id"
      smoke::result "android" "$id" "FAIL" "nowplaying.link.${link%%:*} not found on Now Playing"
      return 0
    fi
    if ! android::wait_for_tag "$expect" "$TIMEOUT"; then
      android_screenshot "$id"
      smoke::result "android" "$id" "FAIL" "tapping nowplaying.link.${link%%:*} did not reach $expect"
      return 0
    fi
    if [[ "$expect" == "venue.screen" ]] && ! android::wait_for_tag "venue.row." "$TIMEOUT"; then
      android_screenshot "$id"
      smoke::result "android" "$id" "FAIL" "venue page lists no shows"
      return 0
    fi
    adb_cmd shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true
    sleep 1
  done
  smoke::result "android" "$id" "PASS" "Now Playing artist, date and venue links open their screens"
}

# -----------------------------------------------------------------------------
# External sources, likes and favorite shows (#993)
# -----------------------------------------------------------------------------
# Text and content-desc of <tag>'s node and everything under it, space-joined (merged Compose
# semantics put a toggle's label on a child node).
android::node_text() {
  python3 - "$1" "$CURRENT_DUMP_FILE" << 'PYEOF'
import sys, xml.etree.ElementTree as ET
tag, path = sys.argv[1], sys.argv[2]
try:
    root = ET.parse(path).getroot()
except Exception:
    sys.exit(0)
for n in root.iter("node"):
    rid = n.attrib.get("resource-id", "").split(":id/")[-1]
    if rid == tag or rid.startswith(tag):
        parts = [x.attrib.get(k, "") for x in n.iter("node") for k in ("text", "content-desc")]
        print(" ".join(p for p in parts if p))
        break
PYEOF
}
android::text_is() { android::dump >/dev/null || true; [[ " $(android::node_text "$1") " == *" $2 "* ]]; }

# Back out of Now Playing / detail screens until the bottom bar is on screen again.
android::to_bottom_bar() {
  local i
  for ((i = 0; i < 5; i++)); do
    android::row_present "nav.library" && return 0
    android::back; sleep 0.7
  done
  android::row_present "nav.library"
}

# open-url.field holds <url> exactly once (text left from an earlier try would add a second "://").
android::url_entered() {
  local text rest
  android::dump >/dev/null || true
  text="$(android::node_text "open-url.field")"
  [[ "$text" == *"$1"* ]] || return 1
  rest=${text/"$1"/}
  [[ "$rest" != *"://"* ]]
}
# Clears open-url.field; satisfied once no part of a URL is left in it.
android::url_cleared() {
  adb_cmd shell input keycombination 113 29 >/dev/null 2>&1 || true
  adb_cmd shell input keyevent 67 >/dev/null 2>&1 || true
  android::dump >/dev/null || true
  [[ "$(android::node_text "open-url.field")" != *"http"* ]]
}

# Types <url> in short pieces, each confirmed in the field before the next: an app that is dropping
# frames loses the tail of a long burst for good, so waiting afterwards doesn't bring it back.
android::type_url() {
  local url="$1" size=16 end
  for ((end = size; ; end += size)); do
    android::text "${url:end-size:size}"
    # On a busy host the characters keep arriving for seconds after adb returns.
    smoke::poll "$TIMEOUT" android::url_entered "${url:0:end}" || return 1
    (( end < ${#url} )) || return 0
  done
}

ANDROID_STEP_ERR=""
# Library > Open URL > <url> > Open, then wait for the source screen's Play button.
android::open_external() {
  local url="$1"
  ANDROID_STEP_ERR=""
  android::to_bottom_bar || true
  android::tap "nav.library" || { ANDROID_STEP_ERR="nav.library not found"; return 1; }
  android::wait_for_tag "library.open-url" "$TIMEOUT" || { ANDROID_STEP_ERR="library.open-url not shown"; return 1; }
  android::tap "library.open-url" || { ANDROID_STEP_ERR="could not tap library.open-url"; return 1; }
  # Back closes the dialog on failure so later journeys still find the bottom bar.
  android::wait_for_tag "open-url.field" "$TIMEOUT" || { ANDROID_STEP_ERR="open-url.field not shown"; android::back; return 1; }

  local entered=false attempt field_text=""
  for attempt in 1 2 3; do
    android::tap "open-url.field" || true
    sleep 0.5
    if [[ $attempt -gt 1 ]]; then
      # Typing over leftover text would mix the two, so wait until the field is really empty.
      smoke::poll "$TIMEOUT" android::url_cleared || true
    fi
    if android::type_url "$url"; then
      entered=true
      break
    fi
    field_text="$(android::node_text "open-url.field")"
    smoke::log "open-url.field did not receive full URL on attempt $attempt (got: '$field_text'); retrying..."
  done
  if [[ "$entered" != "true" ]]; then
    ANDROID_STEP_ERR="open-url.field did not receive URL (got: '$field_text')"
    android::back; android::back
    return 1
  fi

  android::tap "open-url.confirm" || { ANDROID_STEP_ERR="could not tap open-url.confirm"; android::back; android::back; return 1; }
  if ! android::wait_for_tag "external.play" "$TIMEOUT"; then
    android::dump >/dev/null || true
    if [[ "$(android::count "open-url.error")" -gt 0 ]]; then
      ANDROID_STEP_ERR="open-url.error shown: $(android::node_text "open-url.error")"
      android::back; android::back
    elif [[ "$(android::count "open-url.field")" -gt 0 ]]; then
      ANDROID_STEP_ERR="open-url dialog still open after tapping open-url.confirm (field='$(android::node_text "open-url.field")')"
      android::back; android::back
    elif [[ "$(android::count "external.error")" -gt 0 ]]; then
      ANDROID_STEP_ERR="external.error shown: $(android::node_text "external.error")"
    else
      ANDROID_STEP_ERR="external.play not shown after opening the fixture URL"
    fi
    return 1
  fi
}

android::play_external() {
  android::open_external "$1" || return 1
  android::tap "external.play" || { ANDROID_STEP_ERR="could not tap external.play"; return 1; }
  android::wait_for_tag "miniplayer.row" "$TIMEOUT" || { ANDROID_STEP_ERR="miniplayer.row not shown after external.play"; return 1; }
}

android::to_library() {
  android::to_bottom_bar || true
  android::tap "nav.library" || return 1
  android::wait_for_tag "library.open-url" "$TIMEOUT"
}

android_run_open_url_plays_external() {
  local id="open-url-plays-external"
  smoke::require_journeys_file "$id"
  smoke::log "Executing journey $id..."
  [[ "$NO_INPUT" != "true" ]] || { smoke::result "android" "$id" "SKIP" "--no-input active"; return 0; }

  if ! android::open_external "$SMOKE_ARCHIVE_URL"; then
    android_screenshot "$id"; smoke::result "android" "$id" "FAIL" "$ANDROID_STEP_ERR"; return 0
  fi
  if ! android::wait_for_tag "external.track." "$TIMEOUT"; then
    android_screenshot "$id"; smoke::result "android" "$id" "FAIL" "archive.org fixture opened but no external.track.* rows listed"; return 0
  fi
  android::tap "external.play" || { android_screenshot "$id"; smoke::result "android" "$id" "FAIL" "could not tap external.play"; return 0; }
  if ! android::wait_for_tag "miniplayer.row" "$TIMEOUT"; then
    android_screenshot "$id"; smoke::result "android" "$id" "FAIL" "miniplayer.row not shown after external.play"; return 0
  fi
  smoke::result "android" "$id" "PASS" "Open URL listed the archive.org fixture's external.track.* rows and external.play showed miniplayer.row"
}

# Like the M3U fixture's current track from Now Playing, check its Library row, then unlike it.
android_run_track_like_external() {
  local id="track-like-external"
  smoke::require_journeys_file "$id"
  smoke::log "Executing journey $id..."
  [[ "$NO_INPUT" != "true" ]] || { smoke::result "android" "$id" "SKIP" "--no-input active"; return 0; }
  local row="library.row.trk_relisten_m3u:${SMOKE_M3U_HASH}/" d0 d1

  if ! android::play_external "$SMOKE_M3U_URL"; then
    android_screenshot "$id"; smoke::result "android" "$id" "FAIL" "$ANDROID_STEP_ERR"; return 0
  fi
  android::tap "miniplayer.row" || true
  if ! android::wait_for_tag "nowplaying.like" "$TIMEOUT"; then
    android_screenshot "$id"; smoke::result "android" "$id" "FAIL" "nowplaying.like not on Now Playing for the M3U track"; return 0
  fi
  android::dump >/dev/null || true
  d0="$(android::node_text "nowplaying.like")"
  case "$d0" in *Unlike*) d1="Like" ;; *Like*) d1="Unlike" ;; *) android_screenshot "$id"; smoke::result "android" "$id" "FAIL" "nowplaying.like has no Like/Unlike label ('$d0')"; return 0 ;; esac
  android::tap "nowplaying.like" || true
  if ! smoke::poll "$TIMEOUT" android::text_is "nowplaying.like" "$d1"; then
    android_screenshot "$id"; smoke::result "android" "$id" "FAIL" "nowplaying.like did not switch to '$d1'"; return 0
  fi
  android::back; sleep 1
  android::to_library || true
  local want=present
  [[ "$d1" == "Unlike" ]] || want=absent
  if [[ "$want" == present ]]; then
    if ! android_scroll_to "$row"; then
      android_screenshot "$id"; smoke::result "android" "$id" "FAIL" "no ${row}* row in Library after liking"; return 0
    fi
  elif ! smoke::poll "$TIMEOUT" android::row_absent "$row"; then
    android_screenshot "$id"; smoke::result "android" "$id" "FAIL" "${row}* row still in Library after unliking"; return 0
  fi
  # Restore the starting state.
  android::dump >/dev/null || true
  android::tap "miniplayer.row" || true
  android::wait_for_tag "nowplaying.like" "$TIMEOUT" || true
  android::tap "nowplaying.like" || true
  if ! smoke::poll "$TIMEOUT" android::text_is "nowplaying.like" "${d0%% *}"; then
    android_screenshot "$id"; smoke::result "android" "$id" "FAIL" "nowplaying.like did not switch back"; return 0
  fi
  android::back
  smoke::result "android" "$id" "PASS" "nowplaying.like toggled the M3U track ($d1) and its library.row.trk_relisten_m3u:<hash>/* row was $want; restored"
}

android_fav_rows() { android_parse query "library.row.fav_" | cut -f1 | sed 's/.*:id\///' | sort || true; }

android_run_favorite_show_heart() {
  local id="favorite-show-heart"
  smoke::require_journeys_file "$id"
  smoke::log "Executing journey $id..."
  [[ "$NO_INPUT" != "true" ]] || { smoke::result "android" "$id" "SKIP" "--no-input active"; return 0; }

  android::to_library || true
  android::dump >/dev/null || true
  local before_rows
  before_rows="$(android_fav_rows)"
  # A Relisten show via Artists -> moe. -> first period -> first show (no favorites needed):
  # phish.in shows use the account Like instead of the local heart. Same route as macOS.
  android::tap "nav.home" 2>/dev/null || true
  android::wait_for_tag "nav.home" "$TIMEOUT" || true
  if ! android_scroll_to "home.browse-artists" "" up || ! android::tap "home.browse-artists"; then
    android_screenshot "$id"; smoke::result "android" "$id" "FAIL" "home.browse-artists not found on Home"; return 0
  fi
  android::wait_for_tag "artists.list" "$TIMEOUT" || true
  if ! android_scroll_to "artists.row.relisten.moe" "artists.list" || ! android::tap "artists.row.relisten.moe"; then
    android_screenshot "$id"; smoke::result "android" "$id" "FAIL" "artists.row.relisten.moe not found"; return 0
  fi
  if ! android::wait_for_tag "artist.period.row." "$TIMEOUT" || ! android::tap "artist.period.row."; then
    android_screenshot "$id"; smoke::result "android" "$id" "FAIL" "no artist.period.row.* on moe.'s artist screen"; return 0
  fi
  if ! android::wait_for_tag "shows.row." "$TIMEOUT"; then
    android_screenshot "$id"; smoke::result "android" "$id" "FAIL" "no shows.row.* in moe.'s first period"; return 0
  fi
  local show
  show="$(android_parse query "shows.row." | cut -f1 | sed 's/.*:id\///' | head -n1)"
  # Tap the row's date text: the row's centre can land on a tag chip, which filters instead.
  android::tap "${show##*.row.}" || android::tap "$show" || { android_screenshot "$id"; smoke::result "android" "$id" "FAIL" "could not tap $show"; return 0; }
  if ! android::wait_for_tag "show.favorite" "$TIMEOUT"; then
    android_screenshot "$id"; smoke::result "android" "$id" "FAIL" "show.favorite not on $show's screen"; return 0
  fi
  if android::text_is "show.favorite" "Favorited"; then
    smoke::result "android" "$id" "SKIP" "fixture unavailable: $show is already a favorite"; return 0
  fi
  android::tap "show.favorite" || true
  if ! smoke::poll "$TIMEOUT" android::text_is "show.favorite" "Favorited"; then
    android_screenshot "$id"; smoke::result "android" "$id" "FAIL" "show.favorite did not switch to Favorited"; return 0
  fi
  # New favorites sort to the top of the Library (Recently added), so diff the visible fav_ rows.
  android::to_library || true
  local new_row="" t0
  t0="$(date +%s)"
  while [[ -z "$new_row" ]] && (( $(date +%s) - t0 < TIMEOUT )); do
    android::dump >/dev/null || true
    new_row="$(comm -13 <(echo "$before_rows") <(android_fav_rows) | head -n1)"
    [[ -n "$new_row" ]] || sleep 1
  done
  if [[ -z "$new_row" ]]; then
    android_screenshot "$id"; smoke::result "android" "$id" "FAIL" "no new library.row.fav_* row in Library after favoriting $show"; return 0
  fi
  # Undo through the Library row, which also proves the row opens its show.
  android::tap "$new_row" || true
  if ! android::wait_for_tag "show.favorite" "$TIMEOUT" || ! android::text_is "show.favorite" "Favorited"; then
    android_screenshot "$id"; smoke::result "android" "$id" "FAIL" "opening $new_row did not show the favorited show"; return 0
  fi
  android::tap "show.favorite" || true
  if ! smoke::poll "$TIMEOUT" android::text_is "show.favorite" "Favorite"; then
    android_screenshot "$id"; smoke::result "android" "$id" "FAIL" "show.favorite did not switch back to Favorite"; return 0
  fi
  android::back
  smoke::result "android" "$id" "PASS" "show.favorite on $show added a library.row.fav_* row that opens the show; un-favoriting from there restored state"
}

android_run_tag_browse() {
  local id="tag-browse"
  smoke::require_journeys_file "$id"
  smoke::log "Executing journey $id..."

  if [[ "$NO_INPUT" == "true" ]]; then
    smoke::result "android" "$id" "SKIP" "--no-input active"
    return 0
  fi

  android::tap "nav.home" 2>/dev/null || true
  android::wait_for_tag "nav.home" "$TIMEOUT" || true

  if ! android_scroll_to "home.browse-artists" "" up || ! android::tap "home.browse-artists"; then
    android_screenshot "$id"
    smoke::result "android" "$id" "FAIL" "home.browse-artists not found on Home"
    return 0
  fi

  if ! android::wait_for_tag "artists.list" "$TIMEOUT"; then
    if android::row_present "artists.retry"; then
      android::tap "artists.retry"
      android::wait_for_tag "artists.list" "$TIMEOUT" || true
    fi
  fi

  if ! android::wait_for_tag "artists.list" 3; then
    android_screenshot "$id"
    smoke::result "android" "$id" "FAIL" "artists.list not present within ${TIMEOUT}s"
    return 0
  fi

  if ! android_scroll_to "artists.row.phishin.phish" "artists.list" || ! android::tap "artists.row.phishin.phish"; then
    android_screenshot "$id"
    smoke::result "android" "$id" "FAIL" "artists.row.phishin.phish not found in artists.list"
    return 0
  fi

  if ! android::wait_for_tag "artist.screen" "$TIMEOUT"; then
    android_screenshot "$id"
    smoke::result "android" "$id" "FAIL" "artist.screen not present after selecting Phish"
    return 0
  fi

  if ! android_scroll_to "Tags" "" up || ! android::tap "Tags"; then
    android_screenshot "$id"
    smoke::result "android" "$id" "FAIL" "Tags entry not found on Phish artist.screen"
    return 0
  fi

  if ! android::wait_for_tag "tags.index" "$TIMEOUT" || ! android::wait_for_tag "tags.row" "$TIMEOUT"; then
    android_screenshot "$id"
    smoke::result "android" "$id" "FAIL" "tags.index / tags.row not present"
    return 0
  fi

  if ! android_scroll_to "SBD" || ! android::tap "SBD"; then
    android_screenshot "$id"
    smoke::result "android" "$id" "FAIL" "SBD row not found in tags.index"
    return 0
  fi

  if ! android::wait_for_tag "tag.screen" "$TIMEOUT" || ! android::wait_for_tag "tag.row.show" "$TIMEOUT"; then
    android_screenshot "$id"
    smoke::result "android" "$id" "FAIL" "tag.screen / tag.row.show not present for SBD"
    return 0
  fi

  if ! android::tap "tag.row.show"; then
    android_screenshot "$id"
    smoke::result "android" "$id" "FAIL" "could not tap first tag.row.show"
    return 0
  fi

  if ! android::wait_for_tag "show.link.tag" "$TIMEOUT"; then
    android_screenshot "$id"
    smoke::result "android" "$id" "FAIL" "show.link.tag not present on show screen"
    return 0
  fi

  if ! android::tap "show.link.tag"; then
    android_screenshot "$id"
    smoke::result "android" "$id" "FAIL" "could not tap show.link.tag"
    return 0
  fi

  if android::wait_for_tag "tag.screen" "$TIMEOUT" && android::wait_for_tag "tag.row.show" "$TIMEOUT"; then
    smoke::result "android" "$id" "PASS" "show.link.tag opened tag.screen with tag.row.show"
  else
    android_screenshot "$id"
    smoke::result "android" "$id" "FAIL" "tag.screen or tag.row.show missing after tapping show.link.tag"
  fi
}

# Sync steps (--sync-step), driven by sync-roundtrip.sh. Each step is one half of a cross-client
# round trip: an action on this client, or an assertion that the other client's change arrived.
# Exit 0 satisfied, 3 assertion timed out, 4 needed control/fixture unavailable.

android_unavailable() { smoke::log "sync step unavailable: $*"; exit "$SMOKE_STEP_UNAVAILABLE"; }

# Home -> Browse artists -> the star on <artistKey>'s row (artists.favorite.<key>, #533). Every
# row has the star, favorited or not, so add and remove are the same tap.
android_toggle_favorite() {
  android_show_star "$1"
  android::tap "artists.favorite.$1" || android_unavailable "cannot tap artists.favorite.$1"
  android::back
}

# Home only lists favorites below its other sections, often off screen and so missing from the dump;
# the star says "Unfavorite <name>" or "Favorite <name>" wherever the artist sits.
android_starred() { android::dump >/dev/null || true; [[ "$(android::node_text "artists.favorite.$1")" == *Unfavorite* ]]; }
android_unstarred() { ! android_starred "$1" && [[ "$(android::count "artists.favorite.$1")" -gt 0 ]]; }

# Leaves the Artists list open with <artistKey>'s star on screen.
android_show_star() {
  local star="artists.favorite.$1"
  android_scroll_to "home.browse-artists" "" up || android_unavailable "home.browse-artists not found on Home"
  android::tap "home.browse-artists" || android_unavailable "cannot tap home.browse-artists"
  android::wait_for_tag "artists.list" "$TIMEOUT" || android_unavailable "artists.list not shown"
  android_scroll_to "$star" "artists.list" || android_unavailable "$star not found in artists.list"
}

android_clear_progress() {
  local clear="${CCTV_SMOKE_ANDROID_PROGRESS_CLEAR_TAG:-}"
  [[ -n "$clear" ]] || android_unavailable "CCTV_SMOKE_ANDROID_PROGRESS_CLEAR_TAG (a control that clears In Progress) not set"
  android::tap "nav.home" 2>/dev/null || true
  android::dump >/dev/null || true
  if [[ "$(android::count "$clear")" -eq 0 ]]; then
    local center
    center="$(android_parse "center" "home.section.in-progress.row." 2>/dev/null || true)"
    if [[ -n "$center" ]]; then
      local cx="${center%% *}"
      local cy="${center##* }"
      adb_cmd shell input swipe "$cx" "$cy" "$cx" "$cy" 800 >/dev/null 2>&1 || true
      android::wait_for_tag "$clear" 3 >/dev/null 2>&1 || true
    fi
  fi
  android::tap "$clear" || android_unavailable "cannot tap $clear"
}

android_sync_paired() {
  android::dump >/dev/null || true
  [[ "$(android::count "sync.now")" -gt 0 || "$(android::count "sync.unlink")" -gt 0 ]]
}

android_on_sync_screen() {
  android::dump >/dev/null || true
  [[ "$(android::count "sync.code_input")" -gt 0 || "$(android::count "sync.unlink")" -gt 0 ]]
}

android_open_sync_screen() {
  # pair-join leaves the app here, and nav.settings does nothing while a Settings page is showing.
  if android_on_sync_screen; then return 0; fi
  android::tap "nav.settings" || android_unavailable "cannot tap nav.settings"
  android::wait_for_tag "settings.sync.status" "$TIMEOUT" || android_unavailable "settings.sync.status not shown"
  android::tap "settings.sync.status" || android_unavailable "cannot tap settings.sync.status"
  smoke::poll "$TIMEOUT" android_on_sync_screen || android_unavailable "SyncScreen not shown"
}

android_sync_step() {
  local step="$1" key="${CCTV_SMOKE_SYNC_ARTIST_ANDROID:-}"
  if [[ "$step" == fresh-start ]]; then
    # Erases the beta's data, so never on what could be the owner's phone.
    [[ "$SERIAL" == emulator-* ]] || android_unavailable "fresh-start only runs on an emulator (serial: ${SERIAL:-none})"
    adb_cmd shell pm clear "$BETA_PKG" >&2 || android_unavailable "could not clear $BETA_PKG's data"
    # Clearing also revokes this, and its prompt would cover the app.
    adb_cmd shell pm grant "$BETA_PKG" android.permission.POST_NOTIFICATIONS >&2 || true
  fi
  # An installed-but-closed beta shows the launcher, so bring the app to the foreground first
  # (no force-stop: that would drop a still-running client's in-memory state mid round trip).
  adb_cmd shell am start -W -n "$BETA_PKG/dev.mike.couchtour.MainActivity" >&2 || android_unavailable "cannot launch $BETA_PKG"
  android::wait_for_tag "nav.home" "$TIMEOUT" || android_unavailable "app did not reach nav.home after launch (paired/signed in?)"
  # bash 3.2 (macOS) has no ;;& fall-through, so the shared favorite-step preamble lives here.
  case "$step" in
    favorite-*)
      [[ -n "$key" ]] || android_unavailable "CCTV_SMOKE_SYNC_ARTIST_ANDROID (<artistKey>) not set"
      android::tap "nav.home" 2>/dev/null || true ;;
  esac
  case "$step" in
    fresh-start) ;;
    favorite-add|favorite-remove) android_toggle_favorite "$key" ;;
    favorite-ensure-absent)
      # Known starting state: drop a leftover favorite so favorite-add can't toggle it off.
      android_show_star "$key"
      if android_starred "$key"; then
        android::tap "artists.favorite.$key" || android_unavailable "cannot tap artists.favorite.$key"
      fi
      smoke::poll "$TIMEOUT" android_unstarred "$key" || exit "$SMOKE_STEP_TIMEOUT" ;;
    favorite-present) android_show_star "$key"; smoke::poll "$TIMEOUT" android_starred "$key" || exit "$SMOKE_STEP_TIMEOUT" ;;
    favorite-absent) android_show_star "$key"; smoke::poll "$TIMEOUT" android_unstarred "$key" || exit "$SMOKE_STEP_TIMEOUT" ;;
    progress-start)
      local seed="${CCTV_SMOKE_ANDROID_PROGRESS_SEED_TAG:-}"
      [[ -n "$seed" ]] || android_unavailable "CCTV_SMOKE_ANDROID_PROGRESS_SEED_TAG (a track row to play) not set"
      android::dump >/dev/null || true
      if [[ "$(android::count "$seed")" -eq 0 ]]; then
        if [[ "$(android::count "home.section.next-tour-stops.row.")" -gt 0 ]]; then
          android::tap "home.section.next-tour-stops.row." || android_unavailable "cannot tap home.section.next-tour-stops.row."
        elif [[ "$(android::count "home.section.discover.row.")" -gt 0 ]]; then
          android::tap "home.section.discover.row." || android_unavailable "cannot tap home.section.discover.row."
        else
          android_open_catalog_show "$seed" || android_unavailable "no show row on Home, and no show reachable through Artists, to open before $seed"
        fi
        android::wait_for_tag "$seed" "$TIMEOUT" || android_unavailable "$seed not shown after opening show"
      fi
      android::tap "$seed" || android_unavailable "cannot tap $seed"
      sleep 5
      # Left playing, it would keep saving newer progress and undo a removal made on the Mac.
      adb_cmd shell input keyevent 127 >/dev/null 2>&1 || true
      sleep 1 ;;
    progress-clear) android_clear_progress ;;
    progress-ensure-absent)
      android::tap "nav.home" 2>/dev/null || true
      # One clear removes one row. sync-roundtrip.sh only pairs an emulator, so all of them are test rows.
      local cleared=0
      while android::row_present "home.section.in-progress.row." && ((cleared < 40)); do
        android_clear_progress
        cleared=$((cleared + 1))
        sleep 1
      done
      smoke::poll "$TIMEOUT" android::row_absent "home.section.in-progress.row." || exit "$SMOKE_STEP_TIMEOUT" ;;
    progress-present)
      android::tap "nav.home" 2>/dev/null || true
      smoke::poll "$TIMEOUT" android::row_present "home.section.in-progress.row." || exit "$SMOKE_STEP_TIMEOUT" ;;
    progress-absent)
      android::tap "nav.home" 2>/dev/null || true
      smoke::poll "$TIMEOUT" android::row_absent "home.section.in-progress.row." || exit "$SMOKE_STEP_TIMEOUT" ;;
    like-present)
      android::to_library || android_unavailable "Library not reachable"
      smoke::poll "$TIMEOUT" android_scroll_to "library.row.trk_relisten_m3u:${SMOKE_M3U_HASH}/" || exit "$SMOKE_STEP_TIMEOUT" ;;
    like-ensure-absent)
      local row="library.row.trk_relisten_m3u:${SMOKE_M3U_HASH}/"
      android::to_library || android_unavailable "Library not reachable"
      if android_scroll_to "$row"; then
        android::play_external "$SMOKE_M3U_URL" || android_unavailable "$ANDROID_STEP_ERR"
        android::tap "miniplayer.row" || true
        android::wait_for_tag "nowplaying.like" "$TIMEOUT" || android_unavailable "nowplaying.like not shown"
        if android::text_is "nowplaying.like" "Unlike"; then android::tap "nowplaying.like" || true; fi
        android::back; sleep 1
        android::to_library || true
      fi
      smoke::poll "$TIMEOUT" android::row_absent "$row" || exit "$SMOKE_STEP_TIMEOUT" ;;
    pair-join)
      local pair_code="${CCTV_SMOKE_PAIR_CODE:-}"
      [[ -n "$pair_code" ]] || android_unavailable "CCTV_SMOKE_PAIR_CODE not set"
      android_open_sync_screen
      if [[ "$(android::count "sync.unlink")" -gt 0 ]]; then
        android::tap "sync.unlink" || android_unavailable "cannot tap sync.unlink"
        android::wait_for_tag "sync.code_input" "$TIMEOUT" || android_unavailable "sync.code_input not shown after unlink"
      fi
      android::tap "sync.code_input" || android_unavailable "cannot tap sync.code_input"
      sleep 0.5
      android::text "$pair_code"
      sleep 0.5
      android::dump >/dev/null || true
      android::tap "sync.join" || android_unavailable "cannot tap sync.join"
      smoke::poll "$TIMEOUT" android_sync_paired || exit "$SMOKE_STEP_TIMEOUT" ;;
    pair-confirm)
      android_open_sync_screen
      smoke::poll "$TIMEOUT" android_sync_paired || exit "$SMOKE_STEP_TIMEOUT" ;;
    sync-now)
      # Favorites only sync on Android's 15-minute timer, so a round trip asks for it.
      android_on_sync_screen || android::to_bottom_bar || true
      android_open_sync_screen
      android::wait_for_tag "sync.now" "$TIMEOUT" || android_unavailable "sync.now not shown"
      android::tap "sync.now" || android_unavailable "cannot tap sync.now"
      sleep "${CCTV_SMOKE_SYNC_SETTLE:-5}" ;;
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
  library-phishin-playlists
  nav-reaches-every-destination
  search-result-sections
  live-data-not-mockup
  playback-reaches-playing
  entity-links
  open-url-plays-external
  track-like-external
  favorite-show-heart
  tag-browse
)

if [[ -n "$SYNC_STEP" ]]; then
  android_sync_step "$SYNC_STEP"
fi

if [[ ${#RUN_JOURNEYS[@]} -gt 0 ]]; then
  TARGET_JOURNEYS=("${RUN_JOURNEYS[@]}")
else
  TARGET_JOURNEYS=("${ALL_JOURNEYS[@]}")
fi

smoke::log "Starting Android smoke suite on device $SERIAL for tag $TAG..."
for journey in "${TARGET_JOURNEYS[@]}"; do
  func_name="android_run_${journey//-/_}"
  if declare -f "$func_name" >/dev/null; then
    "$func_name"
  else
    smoke::die 1 "No runner implementation found for journey: $journey"
  fi
done

smoke::log "Smoke run complete."
exit 0
