#!/usr/bin/env bash
# Empties the staging D1 database (every table in sync/schema.sql)
# for smoke tests, or with --pair-code only the sync group that code belongs to, which leaves
# every other paired beta alone.
#
# Hard-guarded: refuses to run against any database other than
# couch-tour-sync-staging, and requires an explicit --yes to perform the remote write.
# Defaults to a dry run printing the commands to execute.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

DATABASE="couch-tour-sync-staging"
CONFIRMED=false
PAIR_CODE=""
SCOPED=false
DRY_RUN=false

usage() {
    echo "Usage: $0 [--database=<name>] [--pair-code=<code>] [--yes] [--dry-run]"
    echo ""
    echo "Options:"
    echo "  --database=<name>  Target database (must be 'couch-tour-sync-staging')"
    echo "  --pair-code=<code> Only clear the sync group this pairing code was issued for"
    echo "  --yes              Perform the remote reset (default is dry run)"
    echo "  --dry-run          Explicitly request a dry run"
    echo "  -h, --help         Show this help message"
    exit 1
}

# Read prod database name and id from sync/wrangler.toml for hard guard
WRANGLER_TOML="$REPO_ROOT/sync/wrangler.toml"
PROD_DB_NAME="couch-tour-sync"
PROD_DB_ID="20840aeb-15d2-4dd8-ba5a-c1e78233cea2"

if [[ -f "$WRANGLER_TOML" ]]; then
    parsed_name="$(grep -E '^[[:space:]]*database_name[[:space:]]*=' "$WRANGLER_TOML" | head -n 1 | sed -E 's/.*"([^"]+)".*/\1/')"
    parsed_id="$(grep -E '^[[:space:]]*database_id[[:space:]]*=' "$WRANGLER_TOML" | head -n 1 | sed -E 's/.*"([^"]+)".*/\1/')"
    [[ -n "$parsed_name" ]] && PROD_DB_NAME="$parsed_name"
    [[ -n "$parsed_id" ]] && PROD_DB_ID="$parsed_id"
fi

while [[ $# -gt 0 ]]; do
    case "$1" in
        --database=*)
            DATABASE="${1#*=}"
            shift
            ;;
        --database)
            DATABASE="$2"
            shift 2
            ;;
        --db=*)
            DATABASE="${1#*=}"
            shift
            ;;
        --db)
            DATABASE="$2"
            shift 2
            ;;
        --pair-code=*)
            PAIR_CODE="${1#*=}"
            SCOPED=true
            shift
            ;;
        --yes)
            CONFIRMED=true
            shift
            ;;
        --dry-run|-n)
            DRY_RUN=true
            shift
            ;;
        -h|--help)
            usage
            ;;
        *)
            if [[ "$1" != -* && "$DATABASE" == "couch-tour-sync-staging" ]]; then
                DATABASE="$1"
                shift
            else
                echo "Unknown option: $1" >&2
                usage
            fi
            ;;
    esac
done

# Hard guard: refuse to run against prod database name, prod database id, or anything other than staging
if [[ "$DATABASE" == "$PROD_DB_NAME" || "$DATABASE" == "$PROD_DB_ID" ]]; then
    echo "ERROR: Refusing to run against production database '$DATABASE'!" >&2
    exit 1
fi

if [[ "$DATABASE" != "couch-tour-sync-staging" ]]; then
    echo "ERROR: Refusing to run against database '$DATABASE'. Only 'couch-tour-sync-staging' is permitted." >&2
    exit 1
fi

# Every table in sync/schema.sql, with groups last because the rest reference it.
TABLES=(progress favorite_artists favorite_shows liked_tracks external_sources seqs pairings devices groups)
# reset_sql [<groupId>] -> the DELETEs for one group, or for everything.
reset_sql() {
    local table column sql=""
    for table in "${TABLES[@]}"; do
        column=groupId
        [[ "$table" != groups ]] || column=id
        sql+="DELETE FROM $table${1:+ WHERE $column = '$1'}; "
    done
    printf '%s' "${sql% }"
}
SQL_COMMAND="$(reset_sql)"

# The pairings table holds only the SHA-256 of each code (sync/src/index.ts).
if [[ "$SCOPED" == true ]]; then
    if [[ ! "$PAIR_CODE" =~ ^[A-Za-z0-9-]+$ ]]; then
        echo "ERROR: --pair-code must be the code the Mac showed" >&2
        exit 1
    fi
    code_hash="$(printf '%s' "$PAIR_CODE" | { shasum -a 256 2>/dev/null || sha256sum; } | cut -d' ' -f1)"
    LOOKUP_SQL="SELECT groupId FROM pairings WHERE codeHash = '$code_hash'"
    SQL_COMMAND="$(reset_sql "<groupId>")"
fi

if [[ "$CONFIRMED" != "true" || "$DRY_RUN" == "true" ]]; then
    echo "Dry run: smoke sync reset for $DATABASE"
    [[ "$SCOPED" != true ]] || echo "Group lookup: $LOOKUP_SQL"
    echo "Command to execute:"
    echo "  wrangler d1 execute $DATABASE --remote --command=\"$SQL_COMMAND\""
    echo ""
    echo "Pass --yes to execute remotely against $DATABASE."
    exit 0
fi

echo "Resetting staging sync database: $DATABASE..."
cd "$REPO_ROOT/sync"
WRANGLER=(wrangler)
command -v wrangler >/dev/null 2>&1 || WRANGLER=(npx wrangler)
if [[ "$SCOPED" == true ]]; then
    found="$("${WRANGLER[@]}" d1 execute "$DATABASE" --remote --json --command="$LOOKUP_SQL")"
    group_id="$(printf '%s' "$found" | sed -nE 's/.*"groupId"[[:space:]]*:[[:space:]]*"([A-Za-z0-9_-]+)".*/\1/p' | head -n 1)"
    if [[ -z "$group_id" ]]; then
        echo "ERROR: no sync group found for that pairing code; nothing was deleted." >&2
        exit 1
    fi
    SQL_COMMAND="$(reset_sql "$group_id")"
fi
"${WRANGLER[@]}" d1 execute "$DATABASE" --remote --command="$SQL_COMMAND"
echo "Staging database $DATABASE reset successfully."
