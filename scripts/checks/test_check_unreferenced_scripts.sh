#!/usr/bin/env bash
# Self-test for check-unreferenced-scripts.sh: passes on the real repository, passes when
# a temp repo's test/check scripts are referenced in workflows (or allowlisted), and fails
# when an unreferenced test_*.py, test_*.sh, test-*.sh, check_*.sh, or check-*.sh script exists.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
check="$here/check-unreferenced-scripts.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

[ -x "$check" ] || { echo "FAIL: check script not found or not executable: $check" >&2; exit 1; }

# 1. Real repository must pass
"$check" || { echo "FAIL: real repository should pass" >&2; exit 1; }

# Helper to build a minimal temp repo
setup_repo() {
  local root="$1"
  mkdir -p "$root/scripts/checks" "$root/macos/scripts" "$root/.github/workflows"
  touch "$root/scripts/test_ok.py" \
        "$root/scripts/test-ok.sh" \
        "$root/scripts/checks/check-ok.sh" \
        "$root/macos/scripts/check_ok.sh"
  cat << 'EOF' > "$root/.github/workflows/ci.yml"
name: CI
on: pull_request
permissions:
  contents: read
jobs:
  test:
    runs-on: ubuntu-latest
    steps:
      - run: python3 scripts/test_ok.py
      - run: bash scripts/test-ok.sh
      - run: bash scripts/checks/check-ok.sh
      - run: bash macos/scripts/check_ok.sh
EOF
}

# 2. All referenced -> pass
repo_ok="$tmp/ok"
setup_repo "$repo_ok"
REPO_ROOT="$repo_ok" "$check" || { echo "FAIL: all-referenced repo should pass" >&2; exit 1; }

# 3. Unreferenced test_*.py -> fail
repo_bad_py="$tmp/bad_py"
setup_repo "$repo_bad_py"
touch "$repo_bad_py/scripts/test_orphan.py"
if REPO_ROOT="$repo_bad_py" "$check" 2>/dev/null; then
  echo "FAIL: unreferenced test_*.py should fail" >&2
  exit 1
fi

# 4. Unreferenced test_*.sh -> fail
repo_bad_sh="$tmp/bad_sh"
setup_repo "$repo_bad_sh"
touch "$repo_bad_sh/scripts/test_orphan.sh"
if REPO_ROOT="$repo_bad_sh" "$check" 2>/dev/null; then
  echo "FAIL: unreferenced test_*.sh should fail" >&2
  exit 1
fi

# 5. Unreferenced test-*.sh under macos/scripts -> fail
repo_bad_macos="$tmp/bad_macos"
setup_repo "$repo_bad_macos"
touch "$repo_bad_macos/macos/scripts/test-orphan.sh"
if REPO_ROOT="$repo_bad_macos" "$check" 2>/dev/null; then
  echo "FAIL: unreferenced macos/scripts/test-*.sh should fail" >&2
  exit 1
fi

# 6. Unreferenced check-*.sh -> fail
repo_bad_check="$tmp/bad_check"
setup_repo "$repo_bad_check"
touch "$repo_bad_check/scripts/checks/check-orphan.sh"
if REPO_ROOT="$repo_bad_check" "$check" 2>/dev/null; then
  echo "FAIL: unreferenced check-*.sh should fail" >&2
  exit 1
fi

# 7. Allowlisted script (macos/scripts/check-debug-signing.sh) without direct workflow ref -> pass
repo_allow="$tmp/allow"
setup_repo "$repo_allow"
touch "$repo_allow/macos/scripts/check-debug-signing.sh"
REPO_ROOT="$repo_allow" "$check" || { echo "FAIL: allowlisted script should pass" >&2; exit 1; }

# 8. Non-test/check helper script without workflow ref -> pass (ignored)
repo_helper="$tmp/helper"
setup_repo "$repo_helper"
touch "$repo_helper/scripts/helper.sh"
REPO_ROOT="$repo_helper" "$check" || { echo "FAIL: non-test/check helper script should be ignored" >&2; exit 1; }

echo "ok"
