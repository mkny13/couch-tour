#!/usr/bin/env bash
# Fails when any test or check script (test_*.py, test_*.sh, test-*.sh, check_*.sh, check-*.sh)
# under scripts/ or macos/scripts/ is not referenced by at least one .github/workflows/*.yml
# (or explicitly allowlisted below as exercised indirectly / local-only).
# REPO_ROOT and WORKFLOWS_DIR override the defaults (used by test_check_unreferenced_scripts.sh).
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="${REPO_ROOT:-$(cd "$here/../.." && pwd)}"
workflows_dir="${WORKFLOWS_DIR:-$repo_root/.github/workflows}"

python3 - "$repo_root" "$workflows_dir" << 'PYEOF'
import fnmatch
import glob
import os
import re
import sys

repo_root = os.path.abspath(sys.argv[1])
workflows_dir = os.path.abspath(sys.argv[2])

# Scripts intentionally not invoked directly in .github/workflows/*.yml.
ALLOWLIST = {
    # Exercised by macos/scripts/test-debug-signing.sh (run in macos-tests.yml),
    # and run locally/by install.sh against built Debug .app bundles.
    "macos/scripts/check-debug-signing.sh",
}

PATTERNS = ("test_*.py", "test_*.sh", "test-*.sh", "check_*.sh", "check-*.sh")

workflow_files = sorted(
    glob.glob(os.path.join(workflows_dir, "*.yml"))
    + glob.glob(os.path.join(workflows_dir, "*.yaml"))
)
if not workflow_files:
    print(f"FAIL: no workflow files found in {workflows_dir}", file=sys.stderr)
    sys.exit(1)

workflow_lines = []
for wf in workflow_files:
    with open(wf, encoding="utf-8") as fp:
        for line in fp:
            stripped = line.lstrip()
            if not stripped.startswith("#"):
                workflow_lines.append(line)
workflow_text = "".join(workflow_lines)

candidates = []
for rel_dir in ("scripts", os.path.join("macos", "scripts")):
    base = os.path.join(repo_root, rel_dir)
    if not os.path.isdir(base):
        continue
    for dirpath, _, filenames in os.walk(base):
        for name in filenames:
            if any(fnmatch.fnmatch(name, pat) for pat in PATTERNS):
                full = os.path.join(dirpath, name)
                rel = os.path.relpath(full, repo_root).replace(os.sep, "/")
                candidates.append(rel)

candidates.sort()

fail = False
for rel in candidates:
    if rel in ALLOWLIST:
        continue
    pattern = re.compile(
        r"(?<![A-Za-z0-9_./-])" + re.escape(rel) + r"(?![A-Za-z0-9_.-])"
    )
    if not pattern.search(workflow_text):
        print(
            f"FAIL: {rel} is not referenced by any workflow in .github/workflows/ (or allowlist)",
            file=sys.stderr,
        )
        fail = True

if fail:
    sys.exit(1)
PYEOF
