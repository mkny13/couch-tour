#!/usr/bin/env bash
# scripts/smoke/run-smoke.sh
# Orchestrator: run the Mac and Android smoke runners against one beta tag, write
# smoke-reports/<tag>.md via report.sh, and file one issue per failing journey.
#
# Exit codes: 0 = every selected platform ran and a report was written (the report decides
# pass/fail), 1 = usage error, 2 = a platform could not be run (preflight/setup failure).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
REPO_SLUG="mkny13/couch-tour"

# Overridable so the filing flow can be exercised with stubs.
RUN_MAC="${CCTV_SMOKE_RUN_MAC:-$SCRIPT_DIR/run-mac.sh}"
RUN_ANDROID="${CCTV_SMOKE_RUN_ANDROID:-$SCRIPT_DIR/run-android.sh}"
RUN_SYNC="${CCTV_SMOKE_RUN_SYNC:-$SCRIPT_DIR/sync-roundtrip.sh}"
GH_BIN="${CCTV_SMOKE_GH:-gh}"
MAHLER_BIN="${CCTV_SMOKE_MAHLER:-mahler}"

TAG=""; PLATFORM="both"; OUT_DIR="smoke-reports"; FILE_BUGS=true
COMMIT_SCREENSHOTS=false; KEEP_GOING=false; AUTO_VERIFY=false
WAIVE_ARGS=(); WAIVE_IDS=(); RUN_SYNC_JOURNEYS=true
ALLOW_FOCUS=false; [[ "${CCTV_SMOKE_ALLOW_FOCUS:-}" == 1 ]] && ALLOW_FOCUS=true
APK=""; SERIAL=""; AVD="${CCTV_SMOKE_AVD:-}"; BUILD_APK=false
EMULATOR_PID=""
MAC_APP_DIR="${CCTV_SMOKE_MAC_APP_DIR:-/Applications/Couch Tour Beta.app}"
DITTO_BIN="${CCTV_SMOKE_DITTO:-ditto}"
OPEN_BIN="${CCTV_SMOKE_OPEN:-open}"
PKILL_BIN="${CCTV_SMOKE_PKILL:-pkill}"
MAC_READY_CMD="${CCTV_SMOKE_MAC_READY_CMD:-}"
MAC_BOOT_TIMEOUT="${CCTV_SMOKE_MAC_BOOT_TIMEOUT:-60}"
MAC_LAUNCHED_BY_RUNNER=false

ADB_BIN="${CCTV_SMOKE_ADB:-adb}"
if ! command -v "$ADB_BIN" >/dev/null 2>&1; then
  if [[ -x "${ANDROID_HOME:-$HOME/Library/Android/sdk}/platform-tools/adb" ]]; then
    ADB_BIN="${ANDROID_HOME:-$HOME/Library/Android/sdk}/platform-tools/adb"
  fi
fi

stop_emulator() {
  if [[ -n "$EMULATOR_PID" ]]; then
    kill "$EMULATOR_PID" 2>/dev/null || true
    EMULATOR_PID=""
  fi
}
stop_mac_app() {
  if [[ "$MAC_LAUNCHED_BY_RUNNER" == true ]]; then
    "$PKILL_BIN" -x "Couch Tour Beta" 2>/dev/null || true
    MAC_LAUNCHED_BY_RUNNER=false
  fi
}
cleanup() {
  stop_emulator
  stop_mac_app
}
trap cleanup EXIT INT TERM

mac_app_ready() {
  if [[ -n "$MAC_READY_CMD" ]]; then
    bash -c "$MAC_READY_CMD" >/dev/null 2>&1
    return $?
  fi
  pgrep -x "Couch Tour Beta" >/dev/null 2>&1 || return 1
  local has_win
  has_win="$(osascript -l JavaScript - << 'JXA' 2>/dev/null || true
function run() {
  var se = Application("System Events");
  var procs = se.applicationProcesses.whose({name: "Couch Tour Beta"});
  if (procs.length === 0) return false;
  return procs[0].windows().length > 0;
}
JXA
)"
  [[ "$has_win" == "true" ]]
}

# In unattended (--allow-focus) mode, install the tag's Mac beta release and launch it
# so we never test a stale local app or fail preflight because nobody opened it.
prepare_mac_beta() {
  local mac_zip="$RUN_DIR/CouchTourBeta-$TAG.zip"
  if ! "$GH_BIN" release download "$TAG" -R "$REPO_SLUG" --pattern "CouchTourBeta-$TAG.zip" --dir "$RUN_DIR" --clobber >&2 \
     || [[ ! -f "$mac_zip" ]]; then
    echo "ERROR: could not download CouchTourBeta-$TAG.zip from release $TAG" >&2
    NOTRUN_ARGS+=(--not-run "mac - could not download CouchTourBeta-$TAG.zip from release $TAG")
    return 1
  fi

  "$PKILL_BIN" -x "Couch Tour Beta" >/dev/null 2>&1 || true
  local mac_stage="$RUN_DIR/mac-stage"
  rm -rf "$mac_stage"
  mkdir -p "$mac_stage"
  if ! "$DITTO_BIN" -x -k "$mac_zip" "$mac_stage" >&2 || [[ ! -d "$mac_stage/Couch Tour Beta.app" ]]; then
    rm -rf "$mac_stage"
    echo "ERROR: could not extract CouchTourBeta-$TAG.zip" >&2
    NOTRUN_ARGS+=(--not-run "mac - could not extract CouchTourBeta-$TAG.zip")
    return 1
  fi
  mkdir -p "$(dirname "$MAC_APP_DIR")"
  rm -rf "$MAC_APP_DIR"
  mv "$mac_stage/Couch Tour Beta.app" "$MAC_APP_DIR"
  rm -rf "$mac_stage"

  if ! "$OPEN_BIN" "$MAC_APP_DIR" >&2; then
    echo "ERROR: could not launch $MAC_APP_DIR" >&2
    NOTRUN_ARGS+=(--not-run "mac - could not launch $MAC_APP_DIR")
    return 1
  fi
  MAC_LAUNCHED_BY_RUNNER=true

  local mac_deadline=$((SECONDS + MAC_BOOT_TIMEOUT))
  local mac_ready=false
  while true; do
    if mac_app_ready; then
      mac_ready=true
      break
    fi
    if [[ $SECONDS -ge $mac_deadline ]]; then
      break
    fi
    sleep 1
  done
  if [[ "$mac_ready" != true ]]; then
    echo "ERROR: Couch Tour Beta window not ready within ${MAC_BOOT_TIMEOUT}s after launch" >&2
    NOTRUN_ARGS+=(--not-run "mac - Couch Tour Beta window not ready within ${MAC_BOOT_TIMEOUT}s after launch")
    return 1
  fi
  return 0
}

first_emulator_serial() {
  "$ADB_BIN" devices 2>&1 | awk '$1 ~ /^emulator-/ && $2 == "device" { print $1; exit }'
}

usage() {
  cat << 'EOF2'
Usage: scripts/smoke/run-smoke.sh [--tag <tag>] [OPTIONS]

Options:
  --tag <tag>                Beta tag under test (default: git describe --tags --abbrev=0)
  --platform mac|android|both  Platforms to run (default: both)
  --out <dir>                Report directory (default: smoke-reports); report is <dir>/<tag>.md
  --waive <id> - <reason>    Accept a failing journey in the verdict (repeatable)
  --no-file-bugs             Do not file or comment on GitHub issues (exploratory runs)
  --commit-screenshots       Leave smoke-reports/<tag>/*.png unignored; default keeps them local
                             because they show the owner's signed-in library (this repo is public)
  --auto-verify              Post a verify-comment.sh evidence comment on every shipped issue the report
                             marks 'covered' (opt-in; needs the issue list, so not with --no-file-bugs)
  --no-sync                  Skip the two-client sync round trips (they run by default with --platform both
                             and reset the staging sync group afterwards; see README.md)
  --allow-focus              Mac: let the runner take focus (needed when the desktop gate starts the run
                             while the beta is in the background); or set CCTV_SMOKE_ALLOW_FOCUS=1
  --apk <path>               Android: test this APK instead of downloading the tag's release asset
  --serial <id>              Android: adb serial of the emulator/device to use
  --avd <name>               Android: with no emulator attached, boot this AVD headless (or CCTV_SMOKE_AVD);
                             never uses a physical device
  --build-apk                Android: use the locally built APK (runner searches build output) instead of
                             downloading couch-tour-<tag>.apk from the release; not with --apk
  --keep-going               Carry on to the next platform when a runner exits with a usage error
                             (1); a preflight failure (2) never stops the other platform
  -h, --help                 Print this usage message

Exit codes: 0 = all selected platforms ran and a report was written, 1 = usage error,
2 = a platform could not be run (preflight/setup failure; no report if none ran).
EOF2
}

die() { printf 'ERROR: %s\n' "$*" >&2; exit "${2:-1}"; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --tag) [[ -n "${2:-}" ]] || die "--tag requires a value"; TAG="$2"; shift 2 ;;
    --platform) [[ "${2:-}" =~ ^(mac|android|both)$ ]] || die "--platform must be mac, android, or both"; PLATFORM="$2"; shift 2 ;;
    --out) [[ -n "${2:-}" ]] || die "--out requires a directory"; OUT_DIR="$2"; shift 2 ;;
    --waive)
      [[ -n "${2:-}" ]] || die "--waive requires '<id> - <reason>'"
      if [[ "${3:-}" == "-" ]]; then
        [[ -n "${4:-}" ]] || die "--waive $2 needs a reason"
        WAIVE_ARGS+=(--waive "$2" - "$4"); WAIVE_IDS+=("$2"); shift 4
      else
        [[ "$2" == *" - "* ]] || die "--waive expects '<id> - <reason>', got '$2'"
        WAIVE_ARGS+=(--waive "$2"); WAIVE_IDS+=("${2%% - *}"); shift 2
      fi ;;
    --no-file-bugs) FILE_BUGS=false; shift ;;
    --commit-screenshots) COMMIT_SCREENSHOTS=true; shift ;;
    --auto-verify) AUTO_VERIFY=true; shift ;;
    --no-sync) RUN_SYNC_JOURNEYS=false; shift ;;
    --allow-focus) ALLOW_FOCUS=true; shift ;;
    --apk) [[ -n "${2:-}" ]] || die "--apk requires a path"; APK="$2"; shift 2 ;;
    --serial) [[ -n "${2:-}" ]] || die "--serial requires an id"; SERIAL="$2"; shift 2 ;;
    --avd) [[ -n "${2:-}" ]] || die "--avd requires a name"; AVD="$2"; shift 2 ;;
    --build-apk) BUILD_APK=true; shift ;;
    --keep-going) KEEP_GOING=true; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "Unknown argument: $1" ;;
  esac
done

[[ "$AUTO_VERIFY" == false || "$FILE_BUGS" == true ]] || die "--auto-verify cannot be combined with --no-file-bugs"

[[ -z "$APK" || "$BUILD_APK" == false ]] || die "--apk and --build-apk cannot be combined"

cd "$REPO_ROOT"

if [[ -z "$TAG" ]]; then
  TAG="$(git describe --tags --abbrev=0 2>/dev/null || true)"
  [[ -n "$TAG" ]] || die "no tag to report on and none given. Pass --tag <beta-tag>, or fetch tags with: git fetch --tags"
fi

if [[ "$COMMIT_SCREENSHOTS" == true ]]; then
  echo "NOTE: --commit-screenshots: remember to 'git add -f $OUT_DIR/$TAG/*.png'. Check them first; they show the signed-in library." >&2
fi

RUN_DIR="$OUT_DIR/$TAG"
mkdir -p "$RUN_DIR"
PLATFORMS=(); case "$PLATFORM" in both) PLATFORMS=(mac android) ;; *) PLATFORMS=("$PLATFORM") ;; esac

# A tag run tests the tag's released APK, not whatever is in build output. A failed download is a
# not-run, never a silent fallback to a local build.
APK_FAILED=false
if [[ " ${PLATFORMS[*]} " == *" android "* && -z "$APK" && "$BUILD_APK" == false ]]; then
  if "$GH_BIN" release download "$TAG" -R "$REPO_SLUG" --pattern "couch-tour-$TAG.apk" --dir "$RUN_DIR" --clobber >&2 \
     && [[ -f "$RUN_DIR/couch-tour-$TAG.apk" ]]; then
    APK="$RUN_DIR/couch-tour-$TAG.apk"
  else
    APK_FAILED=true
  fi
fi

RESULT_ARGS=(); RESULT_FILES=(); NOTRUN_ARGS=(); ran=0; notrun=0
for plat in "${PLATFORMS[@]}"; do
  results="$RUN_DIR/$plat-results.txt"; errlog="$RUN_DIR/$plat-stderr.txt"
  rm -f "$results"
  runner="$RUN_MAC"; [[ "$plat" == android ]] && runner="$RUN_ANDROID"
  extra=()
  if [[ "$plat" == mac && "$ALLOW_FOCUS" == true ]]; then
    extra+=(--allow-focus)
    if ! prepare_mac_beta; then
      notrun=$((notrun + 1)); continue
    fi
  fi
  if [[ "$plat" == android ]]; then
    if [[ "$APK_FAILED" == true ]]; then
      NOTRUN_ARGS+=(--not-run "android - could not download couch-tour-$TAG.apk from release $TAG (pass --apk or --build-apk)")
      notrun=$((notrun + 1)); continue
    fi
    if [[ -n "$AVD" && -z "$SERIAL" ]]; then
      SERIAL="$(first_emulator_serial)"
      if [[ -z "$SERIAL" ]]; then
        EMULATOR_BIN="${CCTV_SMOKE_EMULATOR:-${ANDROID_HOME:-$HOME/Library/Android/sdk}/emulator/emulator}"
        if [[ ! -x "$EMULATOR_BIN" ]]; then
          reason="emulator binary not found or not executable: $EMULATOR_BIN (set CCTV_SMOKE_EMULATOR)"
          echo "ERROR: $reason" >&2
          NOTRUN_ARGS+=(--not-run "android - $reason")
          notrun=$((notrun + 1)); continue
        fi
        BOOT_TIMEOUT="${CCTV_SMOKE_AVD_TIMEOUT:-180}"
        echo "Booting AVD '$AVD' headless (timeout ${BOOT_TIMEOUT}s)..." >&2
        "$EMULATOR_BIN" -avd "$AVD" -no-window -no-audio -no-snapshot-save >&2 </dev/null &
        EMULATOR_PID=$!
        disown "$EMULATOR_PID" 2>/dev/null || true
        deadline=$((SECONDS + BOOT_TIMEOUT))
        while [[ $SECONDS -lt $deadline ]]; do
          if ! kill -0 "$EMULATOR_PID" 2>/dev/null; then
            EMULATOR_PID=""
            break
          fi
          SERIAL="$(first_emulator_serial)"
          if [[ -n "$SERIAL" && "$("$ADB_BIN" -s "$SERIAL" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" == "1" ]]; then
            break
          fi
          SERIAL=""
          sleep 2
        done
        if [[ -z "$SERIAL" ]]; then
          if [[ -z "$EMULATOR_PID" ]]; then
            reason="emulator for AVD '$AVD' exited before booting"
          else
            stop_emulator
            reason="AVD '$AVD' did not finish booting within ${BOOT_TIMEOUT}s"
          fi
          echo "ERROR: $reason" >&2
          NOTRUN_ARGS+=(--not-run "android - $reason")
          notrun=$((notrun + 1)); continue
        fi
        echo "AVD '$AVD' booted as $SERIAL" >&2
      fi
    elif [[ -z "$SERIAL" && -z "$AVD" ]]; then
      auto_serial="$("$ADB_BIN" devices 2>&1 | awk '$2 == "device" { print $1; exit }')"
      if [[ -n "$auto_serial" ]]; then
        SERIAL="$auto_serial"
      fi
    fi
    [[ -z "$APK" ]] || extra+=(--apk "$APK")
    [[ -z "$SERIAL" ]] || extra+=(--serial "$SERIAL")
    [[ -z "$AVD" ]] || extra+=(--avd "$AVD")
    # The sync round trip below drives the same install, so don't let the journey run remove it.
    [[ "$PLATFORM" != both || "$RUN_SYNC_JOURNEYS" != true ]] || extra+=(--keep-installed)
  fi
  echo "== $plat: $runner" >&2
  rc=0
  # The runners write their screenshots under smoke-reports/<tag>/ relative to the repo root.
  "$runner" --tag "$TAG" --out "$results" ${extra[@]+"${extra[@]}"} 2> >(tee "$errlog" >&2) >/dev/null || rc=$?
  wait 2>/dev/null || true
  case "$rc" in
    0) ran=$((ran + 1)); RESULT_ARGS+=(--results "$results"); RESULT_FILES+=("$results") ;;
    2)
      reason="$(grep -h 'ERROR:' "$errlog" 2>/dev/null | tail -1 | sed 's/^ERROR: //' || true)"
      [[ -n "$reason" ]] || reason="preflight failed (runner exit 2)"
      NOTRUN_ARGS+=(--not-run "$plat - $reason"); notrun=$((notrun + 1)) ;;
    *)
      NOTRUN_ARGS+=(--not-run "$plat - runner exited $rc before completing (see $errlog)"); notrun=$((notrun + 1))
      [[ "$KEEP_GOING" == true ]] || break ;;
  esac
done

# ---- Two-client sync round trips (#406) -------------------------------------------------------
# Needs both clients, so only with --platform both and after both runners finished. The
# orchestrator resets the staging sync group on exit, pass or fail.
if [[ "$PLATFORM" == both && "$RUN_SYNC_JOURNEYS" == true && $notrun -eq 0 ]]; then
  results="$RUN_DIR/sync-results.txt"; errlog="$RUN_DIR/sync-stderr.txt"
  echo "== sync: $RUN_SYNC" >&2
  rc=0
  sync_extra=()
  [[ -z "$SERIAL" ]] || sync_extra+=(--serial "$SERIAL")
  [[ -z "$AVD" ]] || sync_extra+=(--avd "$AVD")
  [[ "$ALLOW_FOCUS" != true ]] || sync_extra+=(--allow-focus)
  "$RUN_SYNC" --tag "$TAG" --out "$results" ${sync_extra[@]+"${sync_extra[@]}"} 2> >(tee "$errlog" >&2) >/dev/null || rc=$?
  wait 2>/dev/null || true
  if [[ $rc -eq 0 ]]; then
    ran=$((ran + 1)); RESULT_ARGS+=(--results "$results"); RESULT_FILES+=("$results")
  else
    reason="$(grep -h 'ERROR:' "$errlog" 2>/dev/null | tail -1 | sed 's/^ERROR: //' || true)"
    [[ -n "$reason" ]] || reason="sync round trips exited $rc (see $errlog)"
    NOTRUN_ARGS+=(--not-run "sync - $reason"); notrun=$((notrun + 1))
  fi
fi

if [[ $ran -eq 0 ]]; then
  echo "No platform could be run; no report written." >&2
  rmdir "$RUN_DIR" 2>/dev/null || true
  for a in "${NOTRUN_ARGS[@]:-}"; do [[ "$a" == --not-run ]] || echo "  $a" >&2; done
  exit 2
fi

# ---- Bug filing -------------------------------------------------------------------------
ISSUE_ARGS=()
file_bug() { # file_bug <journey-id> -> prints issue url (existing or new)
  local id="$1" marker="smoke-journey:$1" plat ev rows="" url num existing
  while IFS=$'\t' read -r plat jid status ev; do
    [[ "$jid" == "$id" && "$status" == FAIL ]] && rows+="- **$plat**: $ev"$'\n'
  done < <(cat "${RESULT_FILES[@]}" 2>/dev/null | grep -v '^#' || true)
  local shot_plat; shot_plat="$(printf '%s' "$rows" | head -1 | sed -E 's/^- \*\*([a-z]+).*/\1/')"

  existing="$("$GH_BIN" issue list -R "$REPO_SLUG" --state open --search "$marker in:title,body" \
      --json number,url,title,body 2>/dev/null \
    | jq -r --arg m "$marker" '[.[] | select((.title + " " + .body) | contains($m))][0] // empty | "\(.number) \(.url)"' 2>/dev/null || true)"
  if [[ -n "$existing" ]]; then
    num="${existing%% *}"; url="${existing#* }"
    "$GH_BIN" issue comment "$num" -R "$REPO_SLUG" --body "<!-- mahler:agent -->
Still failing in smoke run for \`$TAG\` (\`$marker\`):

$rows" >/dev/null 2>&1 || echo "WARN: could not comment on $url" >&2
    echo "Smoke: $id already filed, commented on $url" >&2
    printf '%s' "$url"; return 0
  fi

  local title="Smoke journey failing: $id ($TAG)"
  local body="<!-- $marker -->
Smoke journey \`$id\` failed against beta tag \`$TAG\`.

**Failing on:**
$rows
**Pass condition and steps:** see \`$id\` in [scripts/smoke/JOURNEYS.md](scripts/smoke/JOURNEYS.md).
**Screenshot (local, not committed):** \`$OUT_DIR/$TAG/${shot_plat:-unknown}-$id.png\`
**Marker:** \`$marker\` (used to dedupe later runs).

Found by \`scripts/smoke/run-smoke.sh\`; report: \`$OUT_DIR/$TAG.md\`."
  local out
  if command -v "$MAHLER_BIN" >/dev/null 2>&1; then
    out="$("$MAHLER_BIN" add phish-in "$title" --body "$body" 2>&1)" || { echo "WARN: mahler add failed: $out" >&2; return 1; }
  else
    echo "WARNING: '$MAHLER_BIN' not on PATH; falling back to gh issue create (label still applied)" >&2
    out="$("$GH_BIN" issue create -R "$REPO_SLUG" --title "$title" --body "$body" 2>&1)" || { echo "WARN: gh issue create failed: $out" >&2; return 1; }
  fi
  num="$(printf '%s' "$out" | grep -oE '(issues/|#)[0-9]+' | head -1 | grep -oE '[0-9]+' || true)"
  [[ -n "$num" ]] || { echo "WARN: could not read issue number from: $out" >&2; return 1; }
  "$GH_BIN" issue edit "$num" -R "$REPO_SLUG" --add-label mahler >/dev/null \
    || echo "WARN: could not label #$num 'mahler'; add it by hand" >&2
  url="https://github.com/$REPO_SLUG/issues/$num"
  echo "Smoke: $id filed as $url" >&2
  printf '%s' "$url"
}

if [[ "$FILE_BUGS" == true && ${#RESULT_ARGS[@]} -gt 0 ]]; then
  fail_ids="$(cat "${RESULT_FILES[@]}" | awk -F'\t' '$3=="FAIL"{print $2}' | sort -u)"
  for id in $fail_ids; do
    waived=false
    for w in ${WAIVE_IDS[@]+"${WAIVE_IDS[@]}"}; do [[ "$w" == "$id" ]] && waived=true; done
    [[ "$waived" == true ]] && continue
    if url="$(file_bug "$id")" && [[ -n "$url" ]]; then ISSUE_ARGS+=(--issue "$id=$url"); fi
  done
fi

# ---- Shipped-but-unverified issues (#404) ---------------------------------------------------
# Closed issues still labelled mahler:verifying with no <!-- mahler:verified --> comment. Soft-fail:
# a missing gh/jq or network just means the report has no cross-reference section.
UNVERIFIED_FILE="$RUN_DIR/unverified-issues.tsv"; UNVERIFIED_ARGS=()
if "$GH_BIN" issue list -R "$REPO_SLUG" --state closed --label mahler:verifying --limit 100 \
     --json number,title,body,comments 2>/dev/null \
   | jq -r '.[] | select(([.comments[].body] | any(contains("<!-- mahler:verified -->"))) | not)
            | [.number, .title, .body] | map(tostring | gsub("[\t\r\n]+"; " ")) | join("\t")' \
   > "$UNVERIFIED_FILE" 2>/dev/null; then
  UNVERIFIED_ARGS=(--unverified-issues "$UNVERIFIED_FILE")
else
  echo "WARN: could not list unverified shipped issues; report will omit that section" >&2
fi

# ---- Report -------------------------------------------------------------------------------
REPORT="$OUT_DIR/$TAG.md"
"$SCRIPT_DIR/report.sh" "${RESULT_ARGS[@]}" --tag "$TAG" --out "$REPORT" \
  ${WAIVE_ARGS[@]+"${WAIVE_ARGS[@]}"} ${NOTRUN_ARGS[@]+"${NOTRUN_ARGS[@]}"} ${ISSUE_ARGS[@]+"${ISSUE_ARGS[@]}"} \
  ${UNVERIFIED_ARGS[@]+"${UNVERIFIED_ARGS[@]}"}

# Clear covered issues: the evidence is the report line that names the passing journey.
if [[ "$AUTO_VERIFY" == true && ${#UNVERIFIED_ARGS[@]} -gt 0 ]]; then
  while IFS='|' read -r _ num _ status evidence _; do
    num="${num//[[:space:]]/}"; status="${status//[[:space:]]/ }"; status="${status# }"; status="${status% }"
    [[ "$num" =~ ^#[0-9]+$ && "$status" == covered ]] || continue
    evidence="${evidence# }"; evidence="${evidence% }"; evidence="${evidence//\\|/|}"
    "$SCRIPT_DIR/verify-comment.sh" "$num" "$TAG" "$evidence" >/dev/null \
      || echo "WARN: could not post verification on $num" >&2
  done < <(awk '/^## Unverified shipped issues/{f=1;next} /^## /{f=0} f' "$REPORT")
fi

echo
echo "Report:  $REPORT"
grep '^Smoke: ' "$REPORT"
[[ $notrun -eq 0 ]] || exit 2
exit 0
