# Codebase health: sync backend & scripts (#861, part of #856)

Scope: `sync/src`, `scripts/**/*.py`, `scripts/**/*.sh`, `scripts/smoke/*.sh`. Security was audited separately (#475, #476) and is not repeated here. Next pass: diff against this file.

## Changes since #490

- `sync/src/index.ts` grew from ~700 to ~890 lines (favorite-artist sync, `parseSyncRequest`, `rotateTokenIfDue`, per-route handlers). `handleSync` had grown back to ~98 lines; the pull half is now `pullChanges`.
- Smoke tooling grew to `run-mac.sh` (~1.2k lines), `run-android.sh` (~1.1k), `run-smoke.sh`, `report.sh`; `scripts/checks/check_appcast.py` and `scripts/promote-beta.sh` are new.
- #490 items still hold: `scripts/uat-server.py` `update` split, `parseSyncRequest`/`rotateTokenIfDue` extractions.

## Leaks

| Where | Finding | Action |
|---|---|---|
| `sync/src/index.ts` (all D1 calls) | Every `prepare(...).run/first/all` and `batch` is awaited; no floating promises. The only `waitUntil` (`scheduled`) wraps the purge promise. | None needed |
| `sync/src/index.ts` `readJson` | Reader cancelled on the over-cap path, otherwise drained. No response bodies left unread. | None needed |
| `sync/src` module scope | Only constants; no per-request state. | None needed |
| `scripts/**/*.py` | No `subprocess.Popen`; every `open()` is inside `with`; `check_appcast.py` uses `TemporaryDirectory`. `uat-server.py` `serve_forever` runs for the process lifetime. | None needed |
| `scripts/smoke/run-android.sh`, `run-smoke.sh` | Emulator started with `&` is killed by `stop_emulator` under an EXIT trap (`cleanup` in run-android also removes the dump file). | None needed |
| `scripts/smoke/run-mac.sh:190` (`wait_for_id`) | `mktemp` errfile is removed on every normal path but not on SIGINT/SIGTERM mid-walk; the file is empty/tiny. | Left: run-mac.sh is sourced and a trap here would clobber the caller's EXIT trap. Not worth a follow-up |
| `scripts/smoke/run-android.sh:166` | `trap ... RETURN` in `run_self_tests` stays installed after return (bash semantics); harmless `rm -f ""`. | Left |

No leaks needing a fix.

## Dead code

| Where | Finding | Action |
|---|---|---|
| `sync/src/index.ts` `optionalInt` | Defined, never called. | Removed |
| `scripts/smoke/run-android.sh` `android::query` | Wrapper never called (`android::count`/`wait_for_tag` use `android_parse` directly). | Removed |
| `sync/src/index.ts` (comment) | Stale "line 331" reference. | Reworded |
| `sync/src` exports | `applyIncomingChanges`, `purgeOldTombstones` exported for tests only. | Kept |
| `scripts/**/*.py` | AST scan of top-level functions with a single reference: none. | None |
| `mac_run_*` / `android_run_*` | Dispatched by journey id (`check-journeys.sh` agrees with `journeys*`). | Kept |

Verified: `optionalInt` and `android::query` have zero matches in `sync/` and `scripts/`.

## Complexity

| Where | Finding | Action |
|---|---|---|
| `sync/src/index.ts` `handleSync` (98 lines) | Auth, cursor check, push and pull/cursor computation in one body. | Extracted `pullChanges` (progress/favorite reads and reported seq); now ~55 lines. Behavior unchanged, 45 sync tests pass |
| `scripts/checks/check_appcast.py` `cmd_repair` (153 lines) | Per-version verification (URL parse, gh API, size match, signature + download) inline in the loop. | Extracted `verify_duplicate_group`; `test_check_appcast.sh` passes |
| `scripts/smoke/run-mac.sh` `mac_run_no_unfavorited_in_favorites` (72 lines, longest journey) | Two AX audit loops mixed with verdict. | Extracted `mac_audit_favorites_rows`; `check-journeys.sh` and `test-run-smoke.sh` pass |

Splitting `index.ts` into modules is out of scope.

## Longest functions (before this pass, non-test, approximate lines)

| # | Function | File | Lines |
|---|---|---|---|
| 1 | `cmd_repair` | `scripts/checks/check_appcast.py` | 153 (now ~35) |
| 2 | `applyIncomingChanges` | `sync/src/index.ts` | 107 (mostly comments and SQL) |
| 3 | `handleSync` | `sync/src/index.ts` | 98 (now ~55) |
| 4 | `ax-tree.sh` `run` | `scripts/smoke/ax-tree.sh` | ~100 |
| 5 | `android_run_playback_reaches_playing` | `scripts/smoke/run-android.sh` | 75 |
| 6 | `mac_run_no_unfavorited_in_favorites` | `scripts/smoke/run-mac.sh` | 72 (now ~25) |
| 7 | `mac_run_search_result_sections` | `scripts/smoke/run-mac.sh` | 71 |
| 8 | `run_guard` | `scripts/beta_guard.py` | 67 |
| 9 | `run_self_tests` | `scripts/smoke/run-android.sh` | 66 (mostly an XML fixture) |
| 10 | `applyIncomingFavoriteArtistChanges` | `sync/src/index.ts` | 61 |

Test-only functions are excluded. Shell lengths come from a brace-matching scan, so treat them as approximate.
