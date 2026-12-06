#!/usr/bin/env bash
# scripts/test_smoke_nudge.sh
# Hermetic unit tests for scripts/smoke-nudge.sh weekly staleness check (#358).
# Runs against fake git and gh binaries in a temporary repo directory; no network.
set -euo pipefail

failures=0
ok() { printf 'ok   - %s\n' "$1"; }
bad() { printf 'FAIL - %s\n' "$1"; failures=$((failures + 1)); }
check() { local name="$1"; shift; if "$@"; then ok "$name"; else bad "$name"; fi; }
check_not() { local name="$1"; shift; if "$@"; then bad "$name"; else ok "$name"; fi; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NUDGE_SCRIPT="$SCRIPT_DIR/smoke-nudge.sh"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

BIN_DIR="$TMP/bin"
mkdir -p "$BIN_DIR"

GH_LOG="$TMP/gh.log"
GIT_LOG="$TMP/git.log"
STATE_DIR="$TMP/state"
mkdir -p "$STATE_DIR"

cat > "$BIN_DIR/git" << 'EOF'
#!/bin/sh
echo "$@" >> "$GIT_LOG"
case "$*" in
    *tag*)
        if [ -f "$STATE_DIR/git_tags" ]; then
            cat "$STATE_DIR/git_tags"
        else
            echo "v0.90"
            echo "v0.89"
        fi
        exit 0
        ;;
    *diff*--name-only*)
        if [ -f "$STATE_DIR/git_diff" ]; then
            cat "$STATE_DIR/git_diff"
        fi
        exit 0
        ;;
    *log*--reverse*)
        if [ -f "$STATE_DIR/git_log" ]; then
            cat "$STATE_DIR/git_log"
        fi
        exit 0
        ;;
    *) exit 0 ;;
esac
EOF
chmod +x "$BIN_DIR/git"

cat > "$BIN_DIR/gh" << 'EOF'
#!/bin/sh
echo "$@" >> "$GH_LOG"
case "$1 $2" in
    "release list")
        if [ -f "$STATE_DIR/gh_release_fail" ]; then
            echo "gh: API error" >&2
            exit 1
        fi
        if [ -f "$STATE_DIR/gh_releases" ]; then
            cat "$STATE_DIR/gh_releases"
        else
            echo '[{"tagName":"v0.90","isPrerelease":true,"isDraft":false,"publishedAt":"2026-11-01T00:00:00Z"}]'
        fi
        exit 0
        ;;
    "issue list")
        if [ -f "$STATE_DIR/existing_issue" ]; then
            num="$(cat "$STATE_DIR/existing_issue")"
            title="Smoke run due: v0.90"
            if [ -f "$STATE_DIR/existing_issue_title" ]; then
                title="$(cat "$STATE_DIR/existing_issue_title")"
            fi
            # Output tab-separated matching title
            printf '%s\t%s\t[]\tOPEN\t2026-10-14T00:00:00Z\n' "$num" "$title"
        fi
        exit 0
        ;;
    "issue create")
        title_arg=""
        prev=""
        for arg in "$@"; do
            if [ "$prev" = "--title" ]; then
                title_arg="$arg"
                break
            fi
            prev="$arg"
        done
        echo "42" > "$STATE_DIR/existing_issue"
        printf '%s\n' "$title_arg" > "$STATE_DIR/existing_issue_title"
        echo "https://github.com/mkny13/couch-tour/issues/42"
        exit 0
        ;;
    "issue comment")
        exit 0
        ;;
    *) exit 0 ;;
esac
EOF
chmod +x "$BIN_DIR/gh"

export PATH="$BIN_DIR:$PATH"
export GIT_LOG GH_LOG STATE_DIR

run_nudge() {
    local test_dir="$1"; shift
    local reports_dir="$test_dir/smoke-reports"
    mkdir -p "$reports_dir"
    : > "$GH_LOG"
    : > "$GIT_LOG"
    SMOKE_REPORTS_DIR="$reports_dir" bash "$NUDGE_SCRIPT" "$@"
}

TAG="v0.90"

# 1. Newest pre-release resolution without --tag (resolves v0.90 from gh release list)
T1="$TMP/t1"
mkdir -p "$T1/smoke-reports"
cat > "$T1/smoke-reports/$TAG.md" << 'EOF'
Tag: v0.90
Smoke: PASS
EOF
rc=0
out="$T1/out.log"
run_nudge "$T1" >"$out" 2>&1 || rc=$?
check "1a. tag resolution without --tag exits 0 on passing report" [ "$rc" -eq 0 ]
check "1a. stdout confirms tag resolved and is current" grep -q "Smoke report for v0.90 is current" "$out"
check "1a. gh release list was consulted" grep -q "release list" "$GH_LOG"

# 1b. Explicit --tag flag (uses provided tag, e.g. v0.85)
T1b="$TMP/t1b"
mkdir -p "$T1b/smoke-reports"
cat > "$T1b/smoke-reports/v0.85.md" << 'EOF'
Tag: v0.85
Smoke: PASS
EOF
rc=0
out="$T1b/out.log"
run_nudge "$T1b" --tag v0.85 >"$out" 2>&1 || rc=$?
check "1b. explicit --tag exits 0 when that tag's report is passing" [ "$rc" -eq 0 ]
check "1b. stdout confirms explicit tag" grep -q "Smoke report for v0.85 is current" "$out"

# 2. Report current -> no gh issue call at all
T2="$TMP/t2"
mkdir -p "$T2/smoke-reports"
cat > "$T2/smoke-reports/$TAG.md" << 'EOF'
Tag: v0.90
Smoke: PASS
EOF
rc=0
run_nudge "$T2" >/dev/null 2>&1 || rc=$?
check "2. report current exits 0" [ "$rc" -eq 0 ]
check_not "2. report current makes no gh issue calls" grep -q "issue" "$GH_LOG"

# 3. Report missing -> issue created, exits non-zero
T3="$TMP/t3"
mkdir -p "$T3/smoke-reports"
rm -f "$STATE_DIR/existing_issue"
rc=0
out="$T3/out.log"
run_nudge "$T3" >"$out" 2>&1 || rc=$?
check "3. report missing exits non-zero" [ "$rc" -ne 0 ]
check "3. report missing searches for existing issue" grep -q "issue list" "$GH_LOG"
check "3. report missing creates issue" grep -q "issue create" "$GH_LOG"
check "3. created issue has expected title" grep -q -- "Smoke run due: v0.90" "$GH_LOG"
check "3. created issue has mahler label" grep -q -- "--label mahler" "$GH_LOG"
check "3. state recorded issue 42" [ "$(cat "$STATE_DIR/existing_issue")" = "42" ]

# 4. Second run finds the existing issue and comments instead of creating a duplicate
T4="$TMP/t4"
mkdir -p "$T4/smoke-reports"
# $STATE_DIR/existing_issue already holds 42 from previous test
rc=0
run_nudge "$T4" >/dev/null 2>&1 || rc=$?
check "4. second run exits non-zero" [ "$rc" -ne 0 ]
check "4. second run searches existing issue" grep -q "issue list" "$GH_LOG"
check "4. second run comments on issue 42" grep -q "issue comment 42" "$GH_LOG"
check_not "4. second run does NOT create another issue" grep -q "issue create" "$GH_LOG"

# 5. --dry-run -> no gh issue create/comment calls, prints intended action, exits non-zero
T5="$TMP/t5"
mkdir -p "$T5/smoke-reports"
rm -f "$STATE_DIR/existing_issue"
rc=0
out="$T5/out.log"
run_nudge "$T5" --dry-run >"$out" 2>&1 || rc=$?
check "5. --dry-run on stale exits non-zero" [ "$rc" -ne 0 ]
check_not "5. --dry-run makes no gh issue create call" grep -q "issue create" "$GH_LOG"
check_not "5. --dry-run makes no gh issue comment call" grep -q "issue comment" "$GH_LOG"
check "5. --dry-run prints intended action" grep -q "Would create issue titled 'Smoke run due: v0.90'" "$out"

# 6. Verdict FAIL -> issue created/commented, exits non-zero
T6="$TMP/t6"
mkdir -p "$T6/smoke-reports"
cat > "$T6/smoke-reports/$TAG.md" << 'EOF'
Tag: v0.90
Smoke: FAIL
EOF
rm -f "$STATE_DIR/existing_issue" "$STATE_DIR/existing_issue_title"
rc=0
out="$T6/out.log"
run_nudge "$T6" >"$out" 2>&1 || rc=$?
check "6. verdict FAIL exits non-zero" [ "$rc" -ne 0 ]
check "6. verdict FAIL creates issue" grep -q "issue create" "$GH_LOG"

# 7. Production tag is latest (no newer pre-release), no stale changes -> exits 0, no issue
T7="$TMP/t7"
mkdir -p "$T7/smoke-reports"
cat > "$STATE_DIR/gh_releases" << 'EOF'
[
  {"tagName":"v0.99","isPrerelease":false,"isDraft":false,"publishedAt":"2026-10-28T00:00:00Z"},
  {"tagName":"v0.98","isPrerelease":true,"isDraft":false,"publishedAt":"2026-10-27T00:00:00Z"}
]
EOF
printf 'v0.99\nv0.98\n' > "$STATE_DIR/git_tags"
rm -f "$STATE_DIR/git_diff" "$STATE_DIR/git_log" "$STATE_DIR/existing_issue" "$STATE_DIR/existing_issue_title"
rc=0
out="$T7/out.log"
run_nudge "$T7" >"$out" 2>&1 || rc=$?
check "7. production tag without report exits 0 when no newer beta and no app changes" [ "$rc" -eq 0 ]
check_not "7. production tag does not create or comment on issues" grep -q "issue" "$GH_LOG"

# 8. Pre-release newer than production without passing report -> Smoke run due
T8="$TMP/t8"
mkdir -p "$T8/smoke-reports"
cat > "$STATE_DIR/gh_releases" << 'EOF'
[
  {"tagName":"v0.98","isPrerelease":false,"isDraft":false,"publishedAt":"2026-10-28T00:00:00Z"},
  {"tagName":"v0.99","isPrerelease":true,"isDraft":false,"publishedAt":"2026-11-02T00:00:00Z"}
]
EOF
rm -f "$STATE_DIR/existing_issue" "$STATE_DIR/existing_issue_title"
rc=0
out="$T8/out.log"
run_nudge "$T8" >"$out" 2>&1 || rc=$?
check "8. newer pre-release without report exits non-zero" [ "$rc" -ne 0 ]
check "8. newer pre-release creates Smoke run due issue" grep -q -- "Smoke run due: v0.99" "$GH_LOG"

# 9. Stale (>8 days) app/macos/sync changes since v0.99 with no newer pre-release -> No beta cut since v0.99
T9="$TMP/t9"
mkdir -p "$T9/smoke-reports"
cat > "$STATE_DIR/gh_releases" << 'EOF'
[
  {"tagName":"v0.99","isPrerelease":false,"isDraft":false,"publishedAt":"2026-10-28T00:00:00Z"},
  {"tagName":"v0.98","isPrerelease":true,"isDraft":false,"publishedAt":"2026-10-27T00:00:00Z"}
]
EOF
printf 'v0.99\nv0.98\n' > "$STATE_DIR/git_tags"
printf 'app/src/main/java/Main.kt\n' > "$STATE_DIR/git_diff"
printf '1700000000\n' > "$STATE_DIR/git_log"
rm -f "$STATE_DIR/existing_issue" "$STATE_DIR/existing_issue_title"
rc=0
out="$T9/out.log"
SMOKE_NUDGE_NOW=1700800000 run_nudge "$T9" >"$out" 2>&1 || rc=$?
check "9a. stale (>8d) app changes exit non-zero" [ "$rc" -ne 0 ]
check "9a. stale app changes create No beta cut issue" grep -q -- "No beta cut since v0.99" "$GH_LOG"
check "9a. No beta cut issue has mahler label" grep -q -- "--label mahler" "$GH_LOG"

# 9b. Second run comments on existing No beta cut issue instead of duplicating
rc=0
SMOKE_NUDGE_NOW=1700800000 run_nudge "$T9" >"$out" 2>&1 || rc=$?
check "9b. second stale run exits non-zero" [ "$rc" -ne 0 ]
check "9b. second stale run comments on issue 42" grep -q "issue comment 42" "$GH_LOG"
check_not "9b. second stale run does NOT create duplicate issue" grep -q "issue create" "$GH_LOG"

# 10. Recent (<=8 days) app/macos/sync changes since v0.99 -> exits 0, no issue
T10="$TMP/t10"
mkdir -p "$T10/smoke-reports"
rm -f "$STATE_DIR/existing_issue" "$STATE_DIR/existing_issue_title"
rc=0
out="$T10/out.log"
SMOKE_NUDGE_NOW=1700500000 run_nudge "$T10" >"$out" 2>&1 || rc=$?
check "10. recent (<=8d) app changes exit 0" [ "$rc" -eq 0 ]
check_not "10. recent app changes create no issue" grep -q "issue" "$GH_LOG"

# 11. gh release list failure -> exits non-zero with clear error
T11="$TMP/t11"
mkdir -p "$T11/smoke-reports"
touch "$STATE_DIR/gh_release_fail"
rc=0
out="$T11/out.log"
run_nudge "$T11" >"$out" 2>&1 || rc=$?
rm -f "$STATE_DIR/gh_release_fail"
check "11. gh release list failure exits non-zero" [ "$rc" -ne 0 ]
check "11. gh release list failure prints clear error" grep -qi "release list" "$out"
check_not "11. gh release list failure does not touch issues" grep -q "issue" "$GH_LOG"

if [ "$failures" -gt 0 ]; then
    echo "$failures test(s) failed." >&2
    exit 1
fi
echo "All smoke-nudge tests passed."
