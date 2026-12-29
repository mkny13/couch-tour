#!/usr/bin/env python3
"""Wait for a GitHub release to exist, then upload the macOS release zip (#1221).

Usage:
    python3 scripts/upload_mac_release.py <tag> <zip_path> [--timeout 900] [--interval 15]
"""

import argparse
import os
import subprocess
import sys
import time

DEFAULT_TIMEOUT_SECONDS = 900
DEFAULT_INTERVAL_SECONDS = 15


def _run_gh(args: list[str], timeout: int) -> subprocess.CompletedProcess:
    return subprocess.run(["gh", *args], capture_output=True, text=True, timeout=timeout)


def wait_for_release(tag: str, timeout: int, interval: int) -> str | None:
    """Poll `gh release view <tag>` until it succeeds or `timeout` elapses.

    Returns None when the release exists, or an error string on failure/timeout.
    """
    deadline = time.monotonic() + max(0, timeout)
    last_err = ""
    while True:
        try:
            res = _run_gh(["release", "view", tag], timeout=60)
        except OSError as exc:
            return f"gh not runnable: {exc}"
        except subprocess.TimeoutExpired:
            last_err = "gh release view timed out"
        else:
            if res.returncode == 0:
                return None
            last_err = (res.stderr or res.stdout).strip() or f"gh exited {res.returncode}"

        remaining = deadline - time.monotonic()
        if remaining <= 0:
            return f"release {tag!r} did not appear within {timeout}s ({last_err})"

        sleep_secs = min(max(1, interval), remaining)
        print(f"Release {tag} not ready yet ({last_err}); retrying in {sleep_secs:.0f}s...")
        time.sleep(sleep_secs)


def upload_with_wait(
    tag: str,
    zip_path: str,
    timeout: int = DEFAULT_TIMEOUT_SECONDS,
    interval: int = DEFAULT_INTERVAL_SECONDS,
) -> int:
    """Wait for `tag` release to exist, then upload `zip_path` with `--clobber`."""
    err = wait_for_release(tag, timeout=timeout, interval=interval)
    if err is not None:
        print(f"Error: {err}", file=sys.stderr)
        return 1

    try:
        res = _run_gh(["release", "upload", tag, zip_path, "--clobber"], timeout=300)
    except OSError as exc:
        print(f"Error: gh not runnable during upload: {exc}", file=sys.stderr)
        return 1
    except subprocess.TimeoutExpired:
        print(f"Error: gh release upload timed out for {tag} ({zip_path})", file=sys.stderr)
        return 1

    if res.returncode != 0:
        detail = (res.stderr or res.stdout).strip() or f"gh exited {res.returncode}"
        print(f"Error: failed to upload {zip_path} to release {tag}: {detail}", file=sys.stderr)
        return 1

    if res.stdout and res.stdout.strip():
        print(res.stdout.strip())
    print(f"Uploaded {zip_path} to release {tag}.")
    return 0


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    default_timeout = int(os.environ.get("MAC_RELEASE_WAIT_TIMEOUT", DEFAULT_TIMEOUT_SECONDS))
    default_interval = int(os.environ.get("MAC_RELEASE_WAIT_INTERVAL", DEFAULT_INTERVAL_SECONDS))
    parser = argparse.ArgumentParser(description="Wait for a GitHub release and upload the macOS zip.")
    parser.add_argument("tag", help="Release tag (e.g. v0.109)")
    parser.add_argument("zip_path", help="Path to the macOS release zip")
    parser.add_argument("--timeout", type=int, default=default_timeout, help="Max wait seconds (default: 900)")
    parser.add_argument("--interval", type=int, default=default_interval, help="Poll interval seconds (default: 15)")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    return upload_with_wait(args.tag, args.zip_path, timeout=args.timeout, interval=args.interval)


if __name__ == "__main__":
    sys.exit(main())
