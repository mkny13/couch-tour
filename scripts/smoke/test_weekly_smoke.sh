#!/usr/bin/env bash
# scripts/smoke/test_weekly_smoke.sh
# Hermetic unit tests for scripts/smoke/weekly-smoke.sh (#358).
set -euo pipefail

failures=0
ok() { printf 'ok   - %s\n' "$1"; }
bad() { printf 'FAIL - %s\n' "$1"; failures=$((failures + 1)); }
check() { local name="$1"; shift; if "$@"; then ok "$name"; else bad "$name"; fi; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WEEKLY_SCRIPT="$SCRIPT_DIR/weekly-smoke.sh"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

BIN_DIR="$TMP/bin"
mkdir -p "$BIN_DIR"
STATE_DIR="$TMP/state"
mkdir -p "$STATE_DIR"

GIT_LOG="$TMP/git.log"

cat > "$BIN_DIR/git" << 'EOF'
#!/bin/sh
echo "$@" >> "$GIT_LOG"
case "$1 $2" in
    "tag --list"*)
        echo "v0.88"
        exit 0
        ;;
    "diff --name-only"*)
        if [ -f "$STATE_DIR/app_changed" ]; then
            echo "app/src/main/java/dev/mike/couchtour/MainActivity.kt"
        fi
        exit 0
        ;;
    *) exit 0 ;;
esac
EOF
chmod +x "$BIN_DIR/git"

cat > "$BIN_DIR/mahler" << 'EOF'
#!/bin/sh
case "$*" in
    *desktop*run*)
        if [ -f "$STATE_DIR/gate_busy" ]; then
            exit 75
        fi
        shift 5 # skip mahler desktop run --scheduled --
        exec "$@"
        ;;
    *) exit 0 ;;
esac
EOF
chmod +x "$BIN_DIR/mahler"

ORIG_PATH="$PATH"
export PATH="$BIN_DIR:$PATH"
export GIT_LOG STATE_DIR

# 1. No app code changed: tests existing tag
rm -f "$STATE_DIR/app_changed"
out1="$TMP/out1.log"
bash "$WEEKLY_SCRIPT" --no-gate --dry-run >"$out1" 2>&1
check "1. no app changes mentions existing beta" grep -q "No app code changes since v0.88" "$out1"
check "1. no app changes runs smoke on existing beta" grep -q "run-smoke.sh --tag v0.88" "$out1"
check "1. dry run mentions auto-promote on pass" grep -q "Would auto-promote v0.88 to production" "$out1"

# 2. App code changed: detects change, cuts beta
touch "$STATE_DIR/app_changed"
out2="$TMP/out2.log"
bash "$WEEKLY_SCRIPT" --no-gate --dry-run >"$out2" 2>&1
check "2. app changes detects modified app code" grep -q "App code changed since v0.88" "$out2"
check "2. app changes plans cut-beta" grep -q "Would cut new beta" "$out2"

# 3. Explicit tag flag
out3="$TMP/out3.log"
bash "$WEEKLY_SCRIPT" --no-gate --dry-run --tag v0.80 >"$out3" 2>&1
check "3. explicit tag uses specified tag" grep -q "Using explicit tag: v0.80" "$out3"
check "3. explicit tag runs smoke for that tag" grep -q "run-smoke.sh --tag v0.80" "$out3"

# 4. Gate busy with --no-retry exits 75
touch "$STATE_DIR/gate_busy"
rc=0
# --end-hour 12 pins the retry window: otherwise a run between 06:00 and 12:00 skips the gate and exits 0.
bash "$WEEKLY_SCRIPT" --no-retry --end-hour 12 >/dev/null 2>&1 || rc=$?
check "4. gate busy with --no-retry exits 75" [ "$rc" -eq 75 ]

# 5. Non-dry-run with passing smoke suite: triggers auto-promotion
rm -f "$STATE_DIR/gate_busy"
rm -f "$STATE_DIR/app_changed"
SMOKE_LOG="$TMP/smoke.log"
PROMOTE_LOG="$TMP/promote.log"
MOCK_SMOKE="$BIN_DIR/mock-run-smoke.sh"
cat > "$MOCK_SMOKE" << 'EOF'
#!/bin/sh
echo "smoke: $@" >> "$SMOKE_LOG"
exit 0
EOF
chmod +x "$MOCK_SMOKE"

MOCK_PROMOTE="$BIN_DIR/mock-promote-beta.sh"
cat > "$MOCK_PROMOTE" << 'EOF'
#!/bin/sh
case "$1" in
    --check-only)
        if [ -f "$STATE_DIR/smoke_fails" ]; then
            exit 1
        fi
        exit 0
        ;;
    *)
        echo "promote: $@" >> "$PROMOTE_LOG"
        exit 0
        ;;
esac
EOF
chmod +x "$MOCK_PROMOTE"

export SMOKE_LOG PROMOTE_LOG
rm -f "$STATE_DIR/smoke_fails"
: > "$SMOKE_LOG"
: > "$PROMOTE_LOG"
out5="$TMP/out5.log"
CCTV_WEEKLY_RUN_SMOKE="$MOCK_SMOKE" CCTV_WEEKLY_PROMOTE="$MOCK_PROMOTE" \
    bash "$WEEKLY_SCRIPT" --no-gate >"$out5" 2>&1
check "5. passing smoke triggers auto-promotion" grep -q "promote: v0.88" "$PROMOTE_LOG"
check "5. passing smoke logs auto-promote message" grep -q "auto-promoting to production" "$out5"
check "5. run-smoke receives standing jam-chart-note-details waiver" grep -q -- "--waive jam-chart-note-details - requires interactive jam-chart playback with note expanded" "$SMOKE_LOG"

# 6. Non-dry-run with failing smoke suite: does NOT trigger promotion, beta stays a beta
touch "$STATE_DIR/smoke_fails"
: > "$SMOKE_LOG"
: > "$PROMOTE_LOG"
out6="$TMP/out6.log"
CCTV_WEEKLY_RUN_SMOKE="$MOCK_SMOKE" CCTV_WEEKLY_PROMOTE="$MOCK_PROMOTE" \
    bash "$WEEKLY_SCRIPT" --no-gate >"$out6" 2>&1
check "6. failing smoke does NOT promote" [ ! -s "$PROMOTE_LOG" ]
check "6. failing smoke logs beta stays a beta" grep -q "beta stays a beta" "$out6"

# 7. Non-dry-run when runner exits non-zero (e.g. screen locked #686): does NOT promote
MOCK_SMOKE_FAIL="$BIN_DIR/mock-run-smoke-fail.sh"
cat > "$MOCK_SMOKE_FAIL" << 'EOF'
#!/bin/sh
echo "smoke failed (screen locked / preflight)" >&2
exit 2
EOF
chmod +x "$MOCK_SMOKE_FAIL"

: > "$PROMOTE_LOG"
rc7=0
out7="$TMP/out7.log"
CCTV_WEEKLY_RUN_SMOKE="$MOCK_SMOKE_FAIL" CCTV_WEEKLY_PROMOTE="$MOCK_PROMOTE" \
    bash "$WEEKLY_SCRIPT" --no-gate >"$out7" 2>&1 || rc7=$?
check "7. runner error (exit 2) propagates exit code" [ "$rc7" -eq 2 ]
check "7. runner error does NOT promote" [ ! -s "$PROMOTE_LOG" ]
check "7. runner error logs beta stays a beta" grep -q "beta stays a beta" "$out7"

# 8. Real git: commits and pushes smoke-reports/<tag>.md to origin/main, excludes screenshots
export PATH="$ORIG_PATH"
REMOTE_BARE="$TMP/remote.git"
REPO_DIR="$TMP/repo"
git init --bare -b main "$REMOTE_BARE" >/dev/null 2>&1
git clone "$REMOTE_BARE" "$REPO_DIR" >/dev/null 2>&1
git -C "$REPO_DIR" config user.email "smoke@example.com"
git -C "$REPO_DIR" config user.name "Smoke Bot"
mkdir -p "$REPO_DIR/scripts/smoke" "$REPO_DIR/app"
cp "$WEEKLY_SCRIPT" "$REPO_DIR/scripts/smoke/weekly-smoke.sh"
if [ -f "$SCRIPT_DIR/fixtures.env" ]; then
    cp "$SCRIPT_DIR/fixtures.env" "$REPO_DIR/scripts/smoke/fixtures.env"
    git -C "$REPO_DIR" add scripts/smoke/fixtures.env
fi
chmod +x "$REPO_DIR/scripts/smoke/weekly-smoke.sh"
echo "init" > "$REPO_DIR/README.md"
git -C "$REPO_DIR" add README.md scripts/smoke/weekly-smoke.sh
git -C "$REPO_DIR" commit -m "init" >/dev/null 2>&1
git -C "$REPO_DIR" tag v0.99
git -C "$REPO_DIR" push -u origin main --tags >/dev/null 2>&1

MOCK_SMOKE_WRITE="$BIN_DIR/mock-run-smoke-write.sh"
cat > "$MOCK_SMOKE_WRITE" << 'EOF'
#!/bin/sh
mkdir -p smoke-reports/screenshots
cat > smoke-reports/v0.99.md << REPORT
Tag: v0.99
Smoke: ${MOCK_SMOKE_VERDICT:-PASS}
REPORT
printf 'png' > smoke-reports/screenshots/fail.png
exit "${MOCK_SMOKE_RC:-0}"
EOF
chmod +x "$MOCK_SMOKE_WRITE"

: > "$PROMOTE_LOG"
rm -f "$STATE_DIR/smoke_fails"
out8="$TMP/out8.log"
rc8=0
PATH="$ORIG_PATH" CCTV_WEEKLY_RUN_SMOKE="$MOCK_SMOKE_WRITE" CCTV_WEEKLY_PROMOTE="$MOCK_PROMOTE" \
    bash "$REPO_DIR/scripts/smoke/weekly-smoke.sh" --no-gate --tag v0.99 >"$out8" 2>&1 || rc8=$?
check "8. real git smoke run exits 0" [ "$rc8" -eq 0 ]
check "8. smoke report committed and pushed to origin/main" \
    git -C "$REMOTE_BARE" cat-file -e main:smoke-reports/v0.99.md
check_not_pushed_screenshot() {
    ! git -C "$REMOTE_BARE" ls-tree -r --name-only main | grep -q "screenshots/fail.png"
}
check "8. untracked screenshot is NOT committed or pushed" check_not_pushed_screenshot
check "8. passing smoke still triggers auto-promotion" grep -q "promote: v0.99" "$PROMOTE_LOG"

# 9. Push failure logs warning and preserves smoke_rc (both 0 and non-zero)
git -C "$REPO_DIR" remote set-url origin "$TMP/missing-remote.git"
: > "$PROMOTE_LOG"
out9="$TMP/out9.log"
rc9=0
PATH="$ORIG_PATH" MOCK_SMOKE_RC=2 MOCK_SMOKE_VERDICT=FAIL CCTV_WEEKLY_RUN_SMOKE="$MOCK_SMOKE_WRITE" CCTV_WEEKLY_PROMOTE="$MOCK_PROMOTE" \
    bash "$REPO_DIR/scripts/smoke/weekly-smoke.sh" --no-gate --tag v0.99 >"$out9" 2>&1 || rc9=$?
check "9a. push failure preserves non-zero smoke_rc (2)" [ "$rc9" -eq 2 ]
check "9a. push failure logs warning" grep -qi "warning" "$out9"

: > "$PROMOTE_LOG"
out9b="$TMP/out9b.log"
rc9b=0
PATH="$ORIG_PATH" MOCK_SMOKE_RC=0 MOCK_SMOKE_VERDICT=PASS CCTV_WEEKLY_RUN_SMOKE="$MOCK_SMOKE_WRITE" CCTV_WEEKLY_PROMOTE="$MOCK_PROMOTE" \
    bash "$REPO_DIR/scripts/smoke/weekly-smoke.sh" --no-gate --tag v0.99 >"$out9b" 2>&1 || rc9b=$?
check "9b. push failure with passing smoke preserves exit 0" [ "$rc9b" -eq 0 ]
check "9b. push failure with passing smoke still promotes" grep -q "promote: v0.99" "$PROMOTE_LOG"
check "9b. push failure logs warning" grep -qi "warning" "$out9b"

# 10. Real fixtures.env sets every required var and omits pair code / M3U override
FIXTURES_FILE="$SCRIPT_DIR/fixtures.env"
check "10a. fixtures.env exists" test -f "$FIXTURES_FILE"
check "10b. fixtures.env sets every required var in clean env" env -i PATH="$ORIG_PATH" bash -c '
    set -euo pipefail
    . "$1"
    [ -n "${CCTV_SMOKE_REQUIRED_FIXTURES:-}" ]
    for name in $CCTV_SMOKE_REQUIRED_FIXTURES; do
        eval "val=\${$name:-}"
        [ -n "$val" ] || { echo "empty: $name" >&2; exit 1; }
    done
    [ "${CCTV_SMOKE_SYNC_ARTIST_MAC:-}" = "relisten.moe" ]
    [ "${CCTV_SMOKE_SYNC_ARTIST_ANDROID:-}" = "relisten:moe" ]
    [ "${CCTV_SMOKE_ANDROID_PROGRESS_SEED_TAG:-}" = "show.play" ]
    [ "${CCTV_SMOKE_ANDROID_PROGRESS_CLEAR_TAG:-}" = "home.section.in-progress.clear" ]
    [ "${CCTV_SMOKE_MAC_PROGRESS_SEED_ID:-}" = "show.play" ]
    [ "${CCTV_SMOKE_MAC_PROGRESS_CLEAR_ID:-}" = "home.in_progress.clear" ]
    [ -z "${CCTV_SMOKE_KNOWN_GAP_FIXTURES:-}" ]
    [ -z "${CCTV_SMOKE_M3U_URL+x}" ]
    [ -z "${CCTV_SMOKE_PAIR_CODE+x}" ]
' _ "$FIXTURES_FILE"

# 11. run-smoke stub sees fixture vars exported and known-gap warnings printed
export PATH="$BIN_DIR:$ORIG_PATH"
rm -f "$STATE_DIR/app_changed" "$STATE_DIR/gate_busy" "$STATE_DIR/smoke_fails"
SMOKE_ENV_LOG="$TMP/smoke-env.log"
MOCK_SMOKE_ENV="$BIN_DIR/mock-run-smoke-env.sh"
cat > "$MOCK_SMOKE_ENV" << 'EOF'
#!/bin/sh
env > "$SMOKE_ENV_LOG"
exit 0
EOF
chmod +x "$MOCK_SMOKE_ENV"
export SMOKE_ENV_LOG

: > "$SMOKE_ENV_LOG"
: > "$PROMOTE_LOG"
out11="$TMP/out11.log"
rc11=0
env -u CCTV_SMOKE_SYNC_ARTIST_MAC -u CCTV_SMOKE_SYNC_ARTIST_ANDROID \
    -u CCTV_SMOKE_ANDROID_PROGRESS_SEED_TAG -u CCTV_SMOKE_ANDROID_PROGRESS_CLEAR_TAG \
    -u CCTV_SMOKE_MAC_PROGRESS_SEED_ID -u CCTV_SMOKE_MAC_PROGRESS_CLEAR_ID \
    CCTV_WEEKLY_RUN_SMOKE="$MOCK_SMOKE_ENV" CCTV_WEEKLY_PROMOTE="$MOCK_PROMOTE" \
    bash "$WEEKLY_SCRIPT" --no-gate >"$out11" 2>&1 || rc11=$?
check "11a. run with real fixtures.env exits 0" [ "$rc11" -eq 0 ]
check "11b. run-smoke sees CCTV_SMOKE_SYNC_ARTIST_MAC=relisten.moe" grep -q "^CCTV_SMOKE_SYNC_ARTIST_MAC=relisten.moe$" "$SMOKE_ENV_LOG"
check "11c. run-smoke sees CCTV_SMOKE_SYNC_ARTIST_ANDROID=relisten:moe" grep -q "^CCTV_SMOKE_SYNC_ARTIST_ANDROID=relisten:moe$" "$SMOKE_ENV_LOG"
check "11d. run-smoke sees CCTV_SMOKE_ANDROID_PROGRESS_SEED_TAG=show.play" grep -q "^CCTV_SMOKE_ANDROID_PROGRESS_SEED_TAG=show.play$" "$SMOKE_ENV_LOG"
check "11e. run-smoke sees CCTV_SMOKE_ANDROID_PROGRESS_CLEAR_TAG=home.section.in-progress.clear" grep -q "^CCTV_SMOKE_ANDROID_PROGRESS_CLEAR_TAG=home.section.in-progress.clear$" "$SMOKE_ENV_LOG"
check "11f. run-smoke sees CCTV_SMOKE_MAC_PROGRESS_SEED_ID=show.play" grep -q "^CCTV_SMOKE_MAC_PROGRESS_SEED_ID=show.play$" "$SMOKE_ENV_LOG"
check "11g. run-smoke sees CCTV_SMOKE_MAC_PROGRESS_CLEAR_ID=home.in_progress.clear" grep -q "^CCTV_SMOKE_MAC_PROGRESS_CLEAR_ID=home.in_progress.clear$" "$SMOKE_ENV_LOG"
check "11h. no known-gap warning printed for promoted progress vars" bash -c "! grep -q 'known fixture gap' '$out11'"

# 12. Blanked required var exits 3, prints FIXTURE MISSING, and never calls run-smoke or promote
BAD_FIXTURES="$TMP/bad-fixtures.env"
cat > "$BAD_FIXTURES" << 'EOF'
: "${CCTV_SMOKE_SYNC_ARTIST_MAC:=relisten.moe}"
: "${CCTV_SMOKE_SYNC_ARTIST_ANDROID:=}"
: "${CCTV_SMOKE_REQUIRED_FIXTURES:=CCTV_SMOKE_SYNC_ARTIST_MAC CCTV_SMOKE_SYNC_ARTIST_ANDROID}"
: "${CCTV_SMOKE_KNOWN_GAP_FIXTURES:=}"
EOF
: > "$SMOKE_LOG"
: > "$PROMOTE_LOG"
out12="$TMP/out12.log"
rc12=0
env -u CCTV_SMOKE_SYNC_ARTIST_MAC -u CCTV_SMOKE_SYNC_ARTIST_ANDROID \
    CCTV_WEEKLY_FIXTURES="$BAD_FIXTURES" \
    CCTV_WEEKLY_RUN_SMOKE="$MOCK_SMOKE" CCTV_WEEKLY_PROMOTE="$MOCK_PROMOTE" \
    bash "$WEEKLY_SCRIPT" --no-gate >"$out12" 2>&1 || rc12=$?
check "12a. blanked required var exits 3" [ "$rc12" -eq 3 ]
check "12b. blanked required var prints FIXTURE MISSING" grep -q "FIXTURE MISSING: CCTV_SMOKE_SYNC_ARTIST_ANDROID" "$out12"
check "12c. blanked required var prints SMOKE FIXTURES INCOMPLETE" grep -q "SMOKE FIXTURES INCOMPLETE" "$out12"
check "12d. blanked required var never calls run-smoke" [ ! -s "$SMOKE_LOG" ]
check "12e. blanked required var never calls promote" [ ! -s "$PROMOTE_LOG" ]

# 13. Missing fixtures file exits 3 and never calls run-smoke or promote
: > "$SMOKE_LOG"
: > "$PROMOTE_LOG"
out13="$TMP/out13.log"
rc13=0
CCTV_WEEKLY_FIXTURES="$TMP/does-not-exist.env" \
    CCTV_WEEKLY_RUN_SMOKE="$MOCK_SMOKE" CCTV_WEEKLY_PROMOTE="$MOCK_PROMOTE" \
    bash "$WEEKLY_SCRIPT" --no-gate >"$out13" 2>&1 || rc13=$?
check "13a. missing fixtures file exits 3" [ "$rc13" -eq 3 ]
check "13b. missing fixtures file prints SMOKE FIXTURES INCOMPLETE" grep -q "SMOKE FIXTURES INCOMPLETE" "$out13"
check "13c. missing fixtures file never calls run-smoke" [ ! -s "$SMOKE_LOG" ]
check "13d. missing fixtures file never calls promote" [ ! -s "$PROMOTE_LOG" ]

# 14. --dry-run prints resolved fixture values and preflight verdict
out14="$TMP/out14.log"
rc14=0
env -u CCTV_SMOKE_SYNC_ARTIST_MAC -u CCTV_SMOKE_SYNC_ARTIST_ANDROID \
    bash "$WEEKLY_SCRIPT" --no-gate --dry-run >"$out14" 2>&1 || rc14=$?
check "14a. dry-run exits 0" [ "$rc14" -eq 0 ]
check "14b. dry-run prints resolved MAC fixture" grep -q "CCTV_SMOKE_SYNC_ARTIST_MAC=relisten.moe" "$out14"
check "14c. dry-run prints resolved ANDROID fixture" grep -q "CCTV_SMOKE_SYNC_ARTIST_ANDROID=relisten:moe" "$out14"
check "14d. dry-run prints preflight verdict" grep -q "preflight: PASS" "$out14"

if [ "$failures" -gt 0 ]; then
    echo "$failures test(s) failed." >&2
    exit 1
fi
echo "All weekly-smoke tests passed."
