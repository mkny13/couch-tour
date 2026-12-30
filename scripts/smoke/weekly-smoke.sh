#!/usr/bin/env bash
# scripts/smoke/weekly-smoke.sh
# Weekly scheduled smoke runner for the Mac mini (issue #358, DECISIONS D342).
#
# Rules:
# - Runs between 00:00 and 06:00 local time on the mini through Mahler's desktop gate (mkny13/mahler#779).
# - If the gate is closed (someone using the Mac or outside window), retries later in the window.
#   If it stays closed all night, skips that week's run.
# - If app code changed (app/, macos/, sync/) since the latest vX.Y tag, cuts a beta first
#   via scripts/cut-beta.sh and tests the new tag.
# - If no app code changed, tests the existing latest beta.
# - Auto-promotes to production if and only if the smoke suite passes (smoke-reports/<tag>.md
#   has Smoke: PASS, issue #251). With no passing report, nothing is promoted and the beta stays a beta.
set -euo pipefail

RUN_SMOKE="${CCTV_WEEKLY_RUN_SMOKE:-./scripts/smoke/run-smoke.sh}"
PROMOTE_BIN="${CCTV_WEEKLY_PROMOTE:-./scripts/promote-beta.sh}"
CUT_BETA_BIN="${CCTV_WEEKLY_CUT_BETA:-./scripts/cut-beta.sh}"
FIXTURES_FILE="${CCTV_WEEKLY_FIXTURES:-scripts/smoke/fixtures.env}"

dry_run=0
use_gate=1
retry=1
retry_interval=900
end_hour=6
explicit_tag=""

while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run)
            dry_run=1
            shift
            ;;
        --no-gate)
            use_gate=0
            shift
            ;;
        --no-retry)
            retry=0
            shift
            ;;
        --retry-interval)
            retry_interval="${2:-900}"
            shift 2
            ;;
        --end-hour)
            end_hour="${2:-6}"
            shift 2
            ;;
        -t|--tag)
            explicit_tag="${2:-}"
            shift 2
            ;;
        -h|--help)
            cat << 'EOF'
Usage: scripts/smoke/weekly-smoke.sh [OPTIONS]

Options:
  --dry-run             Print planned actions without cutting beta or running smoke
  --no-gate             Bypass the mahler desktop gate wrapper
  --no-retry            Do not retry if the desktop gate is closed
  --retry-interval SEC  Seconds to wait between gate retries (default: 900 / 15m)
  --end-hour H          Local 24h hour when the night window ends (default: 6)
  -t, --tag TAG         Smoke-test an explicit tag instead of latest / new cut
  -h, --help            Show this help message
EOF
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            exit 1
            ;;
    esac
done

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$repo_root"

# Handle desktop gate if enabled and mahler command is available
if [ "$use_gate" -eq 1 ] && command -v mahler >/dev/null 2>&1; then
    while true; do
        current_hour="$(date +"%H" | sed 's/^0//')"
        current_hour="${current_hour:-0}"

        # If we have reached or passed end_hour and were retrying into the morning
        if [ "$current_hour" -ge "$end_hour" ] && [ "$current_hour" -lt 12 ]; then
            echo "Desktop gate stayed closed through 00:00-06:00 window; skipping this week's smoke run."
            exit 0
        fi

        gate_rc=0
        extra_args=()
        [ "$dry_run" -eq 1 ] && extra_args+=(--dry-run)
        [ -n "$explicit_tag" ] && extra_args+=(--tag "$explicit_tag")
        mahler desktop run --scheduled -- "$0" --no-gate ${extra_args[@]+"${extra_args[@]}"} || gate_rc=$?

        if [ "$gate_rc" -eq 0 ]; then
            exit 0
        fi

        # Exit 75 = mahler desktop EX_DEFERRED (gate closed, Mac busy, or outside window)
        if [ "$gate_rc" -eq 75 ]; then
            if [ "$retry" -ne 1 ]; then
                echo "mahler desktop gate is closed (exit 75); --no-retry set, exiting." >&2
                exit 75
            fi
            echo "mahler desktop gate is closed (exit 75). Retrying in ${retry_interval}s..."
            sleep "$retry_interval"
            continue
        fi

        # Any other failure from the child command
        exit "$gate_rc"
    done
fi

# Inner execution (either gated via mahler desktop run, or --no-gate)
if [ ! -f "$FIXTURES_FILE" ]; then
    echo "FIXTURE MISSING: fixtures file not found: $FIXTURES_FILE" >&2
    echo "SMOKE FIXTURES INCOMPLETE: refusing to run smoke or promote." >&2
    exit 3
fi

set -a
# shellcheck source=scripts/smoke/fixtures.env
. "$FIXTURES_FILE"
set +a

fixture_missing=0
for name in ${CCTV_SMOKE_REQUIRED_FIXTURES:-}; do
    eval "val=\${$name:-}"
    if [ -z "$val" ]; then
        echo "FIXTURE MISSING: $name" >&2
        fixture_missing=1
    fi
done

if [ -z "${CCTV_SMOKE_REQUIRED_FIXTURES:-}" ] || [ "$fixture_missing" -ne 0 ]; then
    echo "SMOKE FIXTURES INCOMPLETE: refusing to run smoke or promote." >&2
    exit 3
fi

for name in ${CCTV_SMOKE_KNOWN_GAP_FIXTURES:-}; do
    eval "val=\${$name:-}"
    if [ -z "$val" ]; then
        echo "WARNING: known fixture gap $name (#1068); in-progress sync journeys will SKIP"
    fi
done

if [ "$dry_run" -eq 1 ]; then
    echo "[dry-run] Fixtures preflight: PASS ($FIXTURES_FILE)"
    for name in ${CCTV_SMOKE_REQUIRED_FIXTURES:-}; do
        eval "val=\${$name:-}"
        echo "[dry-run]   $name=$val"
    done
fi

git fetch --tags -q 2>/dev/null || true

if [ -n "$explicit_tag" ]; then
    target_tag="$explicit_tag"
    echo "Using explicit tag: $target_tag"
else
    # Find latest clean vX.Y tag
    latest="$(git tag --list 'v[0-9]*' --sort=-v:refname 2>/dev/null | grep -E '^v[0-9]+\.[0-9]+$' | head -1 || true)"
    if [ -z "$latest" ]; then
        latest="$(git tag --list 'v*' --sort=-v:refname 2>/dev/null | head -1 || true)"
    fi
    if [ -z "$latest" ]; then
        echo "ERROR: No existing v* tags found." >&2
        exit 1
    fi

    # Check whether app code changed in app/, macos/, or sync/ since latest tag
    app_changes="$(git diff --name-only "$latest"..HEAD -- app/ macos/ sync/ 2>/dev/null || true)"

    if [ -n "$app_changes" ]; then
        echo "App code changed since $latest in app/, macos/, or sync/:"
        echo "$app_changes" | sed 's/^/  /'
        if [ "$dry_run" -eq 1 ]; then
            echo "[dry-run] Would cut new beta via scripts/cut-beta.sh and run smoke tests against it."
            exit 0
        fi
        echo "Cutting beta for weekly smoke run..."
        "$CUT_BETA_BIN" "Weekly smoke automated beta cut"
        new_tag="$(git tag --list 'v[0-9]*' --sort=-v:refname | grep -E '^v[0-9]+\.[0-9]+$' | head -1)"
        target_tag="$new_tag"
    else
        echo "No app code changes since $latest in app/, macos/, or sync/. Smoke testing existing beta $latest."
        target_tag="$latest"
    fi
fi

if [ "$dry_run" -eq 1 ]; then
    echo "[dry-run] Would run: scripts/smoke/run-smoke.sh --tag $target_tag --platform both --allow-focus --avd phishin_test --waive \"jam-chart-note-details - requires interactive jam-chart playback with note expanded\""
    echo "[dry-run] Would auto-promote $target_tag to production if smoke report passes."
    exit 0
fi

echo "Running smoke tests for $target_tag..."
smoke_rc=0
"$RUN_SMOKE" --tag "$target_tag" --platform both --allow-focus --avd phishin_test \
    --waive "jam-chart-note-details - requires interactive jam-chart playback with note expanded" || smoke_rc=$?

report_path="smoke-reports/$target_tag.md"
if [ -n "$(git status --porcelain -- "$report_path" 2>/dev/null || true)" ]; then
    echo "Committing and pushing $report_path to origin/main..."
    if git add -- "$report_path" && git commit -m "chore(smoke): record smoke report for $target_tag" -- "$report_path"; then
        if ! git push origin HEAD:main; then
            if git fetch origin main && git rebase origin/main && git push origin HEAD:main; then
                echo "Pushed $report_path to origin/main after rebase."
            else
                echo "WARNING: Failed to push $report_path to origin/main; continuing with smoke_rc=$smoke_rc." >&2
            fi
        fi
    else
        echo "WARNING: Failed to commit $report_path; continuing with smoke_rc=$smoke_rc." >&2
    fi
fi

if [ "$smoke_rc" -ne 0 ]; then
    echo "Smoke run failed or incomplete for $target_tag (exit $smoke_rc); beta stays a beta."
    exit "$smoke_rc"
fi

# Auto-promote if and only if the smoke report passes (D342, issue #251)
if "$PROMOTE_BIN" --check-only "$target_tag" 2>/dev/null; then
    echo "Smoke report for $target_tag passed: auto-promoting to production (issue #251)..."
    "$PROMOTE_BIN" "$target_tag"
else
    echo "Smoke report for $target_tag did not pass (or had unwaived failures); beta stays a beta."
fi
