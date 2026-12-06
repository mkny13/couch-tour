#!/usr/bin/env bash
# scripts/smoke-nudge.sh
# Weekly staleness check (#358, #945):
# - With --tag: checks smoke-reports/<tag>.md via promote-beta.sh --check-only.
# - Without --tag:
#   1) Checks GitHub releases: if a non-draft pre-release is newer than the latest
#      non-draft production release, checks its smoke report and opens/updates
#      'Smoke run due: <tag>' if missing/failing. Never flags a production tag.
#   2) Otherwise checks if app/, macos/, or sync/ changed since the latest vX.Y tag
#      more than 8 days ago; if so, opens/updates 'No beta cut since <tag>'.
set -euo pipefail

tag=""
dry_run=0

while [ $# -gt 0 ]; do
    case "$1" in
        -t|--tag)
            tag="${2:-}"
            shift 2
            ;;
        --dry-run)
            dry_run=1
            shift
            ;;
        -h|--help)
            echo "Usage: $0 [--tag vX.Y] [--dry-run]" >&2
            exit 0
            ;;
        *)
            echo "Unknown argument: $1" >&2
            echo "Usage: $0 [--tag vX.Y] [--dry-run]" >&2
            exit 1
            ;;
    esac
done

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
promote_script="$script_dir/promote-beta.sh"

upsert_rolling_issue() {
    local title="$1"
    local body="$2"
    local search_query="$title in:title"
    local existing_issue=""

    existing_issue="$(gh issue list --search "$search_query" --state all --limit 10 --json number,title --jq ".[] | select(.title == \"$title\") | .number" 2>/dev/null | head -1 || true)"
    if [ -z "$existing_issue" ]; then
        existing_issue="$(gh issue list --search "$search_query" --state all --limit 10 2>/dev/null | grep -F "$title" | awk '{print $1}' | sed 's/^#//' | head -1 || true)"
    fi

    if [ "$dry_run" -eq 1 ]; then
        if [ -n "$existing_issue" ]; then
            echo "[dry-run] Would comment on existing issue #$existing_issue with body:"
            echo "gh issue comment $existing_issue --body \"...\""
        else
            echo "[dry-run] Would create issue titled '$title':"
            echo "gh issue create --title \"$title\" --label mahler --body \"...\""
        fi
        return 0
    fi

    if [ -n "$existing_issue" ]; then
        echo "Updating existing issue #$existing_issue..."
        gh issue comment "$existing_issue" --body "$body"
    else
        echo "Creating issue: $title..."
        gh issue create --title "$title" --label mahler --body "$body"
    fi
}

check_smoke_report() {
    local target_tag="$1"
    local check_err=""
    if check_err="$("$promote_script" --check-only "$target_tag" 2>&1)"; then
        echo "Smoke report for $target_tag is current (Smoke: PASS)."
        exit 0
    fi

    local reason
    reason="$(printf '%s\n' "$check_err" | head -1)"
    echo "Smoke report for $target_tag is stale: $reason"

    local title="Smoke run due: $target_tag"
    local body
    body=$(cat <<EOF
## Problem

The beta release **$target_tag** does not have a passing smoke report in \`smoke-reports/$target_tag.md\`.
Promotion to production is blocked until smoke tests pass.

- **Tag:** \`$target_tag\`
- **Status:** $reason
- **Blocked command:** \`scripts/promote-beta.sh $target_tag <next-tag> "<release notes>"\`

## Action required

Run smoke tests for \`$target_tag\` and commit the passing report at \`smoke-reports/$target_tag.md\`:

\`\`\`bash
scripts/smoke/run-smoke.sh --tag $target_tag
\`\`\`
EOF
)
    upsert_rolling_issue "$title" "$body"
    exit 1
}

if [ -n "$tag" ]; then
    check_smoke_report "$tag"
fi

releases_json=""
if ! releases_json="$(gh release list --limit 20 --json tagName,isPrerelease,isDraft,publishedAt 2>&1)"; then
    echo "ERROR: gh release list failed: $releases_json" >&2
    exit 1
fi

prerelease_tag="$(printf '%s' "$releases_json" | python3 -c '
import json, sys
from datetime import datetime

data = json.load(sys.stdin)
def ts(item):
    raw = item.get("publishedAt") or ""
    if not raw:
        return datetime.min
    return datetime.fromisoformat(raw.replace("Z", "+00:00"))

non_draft = [r for r in data if not r.get("isDraft")]
prods = [r for r in non_draft if not r.get("isPrerelease")]
pres = [r for r in non_draft if r.get("isPrerelease")]

if not pres:
    sys.exit(0)

latest_pre = max(pres, key=ts)
if not prods:
    print(latest_pre.get("tagName", ""))
    sys.exit(0)

latest_prod = max(prods, key=ts)
if ts(latest_pre) > ts(latest_prod):
    print(latest_pre.get("tagName", ""))
')"

if [ -n "$prerelease_tag" ]; then
    check_smoke_report "$prerelease_tag"
fi

latest="$(git tag --list 'v[0-9]*' --sort=-v:refname 2>/dev/null | grep -E '^v[0-9]+\.[0-9]+$' | head -1 || true)"
if [ -z "$latest" ]; then
    latest="$(git tag --list 'v*' --sort=-v:refname 2>/dev/null | head -1 || true)"
fi
if [ -z "$latest" ]; then
    echo "ERROR: No v* tag found locally." >&2
    exit 1
fi

app_changes="$(git diff --name-only "$latest"..HEAD -- app/ macos/ sync/ 2>/dev/null || true)"
if [ -z "$app_changes" ]; then
    echo "No unreleased app changes since $latest."
    exit 0
fi

earliest_ts="$(git log --reverse --format=%ct "$latest"..HEAD -- app/ macos/ sync/ 2>/dev/null | head -1 || true)"
if [ -z "$earliest_ts" ]; then
    echo "No unreleased app commits found since $latest."
    exit 0
fi

now="${SMOKE_NUDGE_NOW:-$(date +%s)}"
age_secs=$((now - earliest_ts))
stale_threshold=$((8 * 86400))

if [ "$age_secs" -le "$stale_threshold" ]; then
    echo "App changes since $latest are within 8 days (${age_secs}s); no beta nudge needed."
    exit 0
fi

age_days=$((age_secs / 86400))
title="No beta cut since $latest"
body=$(cat <<EOF
## Problem

App code (\`app/\`, \`macos/\`, or \`sync/\`) has unreleased changes since **$latest** (earliest commit is **${age_days} days** old), and no newer beta pre-release has been cut.

- **Latest tag:** \`$latest\`
- **Earliest unreleased app commit age:** ${age_days} days

## Action required

Cut a new beta release or check the Mac mini \`weekly-smoke\` runner:

\`\`\`bash
scripts/cut-beta.sh "Beta cut"
\`\`\`
EOF
)
echo "Unreleased app changes since $latest are ${age_days} days old (>8 days)."
upsert_rolling_issue "$title" "$body"
exit 1
