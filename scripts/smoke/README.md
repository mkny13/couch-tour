# Smoke Tests

This directory is shared with the smoke journey runner (#357). Please coordinate file names rather than adding a second README.

## `ax-tree.sh`

This script dumps the accessibility tree of the running macOS "Couch Tour Beta" app, scoped to the identifiers in `macos/CouchTour/AXIdentifiers.swift`. It is used for cheap, deterministic UI checks (e.g. "is there an Artists row?") without hanging on AppleScript's `entire contents`.

### Prerequisites

You need the beta app installed and running:
```bash
macos/scripts/install-beta.sh
```
Launch "Couch Tour Beta" from `/Applications`.

### Usage

```bash
./scripts/smoke/ax-tree.sh [--max-depth N] [--all] [--identifiers-only]
```

- `--max-depth N`: Override the default maximum depth of 6.
- `--all`: List every element that has an `AXIdentifier`, even if it isn't in `AXIdentifiers.swift`.
- `--identifiers-only`: Print only the identifier column.

### Exit Codes

- `0`: Success
- `2`: App not running
- `3`: No matching elements found

### Example

```bash
$ ./scripts/smoke/ax-tree.sh
home.in_progress	AXGroup	In Progress
home.next_tour_stops	AXGroup	Next Tour Stops
home.discover	AXGroup	Discover
sidebar.nav.artists	AXRow	Artists
sidebar.nav.history	AXRow	History
sidebar.nav.home	AXRow	Home
sidebar.nav.library	AXRow	Library
sidebar.nav.search	AXRow	Search
sidebar.nav.settings	AXRow	Settings
```

## Journeys

Smoke user journeys and pass conditions are defined in [`JOURNEYS.md`](JOURNEYS.md).
Runner result lines follow the tab-separated format `<platform>\t<journey-id>\t<status>\t<evidence>` with status `PASS`, `FAIL`, or `SKIP`.
Exit codes follow the shared convention: `0` = completed run (report decides pass/fail), `1` = usage error, `2` = preflight/setup failure.

## Running the smoke suite

Three entry points, all run from the repo root:

- `scripts/smoke/run-smoke.sh --tag <beta-tag>`: runs both platforms, writes
  `smoke-reports/<tag>.md`, and files bugs. This is the one to use after `scripts/cut-beta.sh`.
- `scripts/smoke/run-mac.sh` / `scripts/smoke/run-android.sh`: one platform, result lines on stdout.
  Add `--out <file>` to also write them to a file.

`run-smoke.sh` options: `--platform mac|android|both`, `--out <dir>`, `--waive <id> - <reason>`,
`--no-file-bugs`, `--commit-screenshots`, `--keep-going`, `--allow-focus` (Mac; or
`CCTV_SMOKE_ALLOW_FOCUS=1`), `--apk <path>`, `--serial <id>`, `--avd <name>`, `--build-apk` (see `--help`).
On Android a tag run downloads `couch-tour-<tag>.apk` from that release (`gh release download`) so it
tests the tag; if the download fails the platform is not-run, never silently a local build. `--build-apk`
uses the locally built APK instead (local dev runs); `--apk` and `--build-apk` are mutually exclusive. Exit codes: `0` = every
selected platform ran and a report was written, `1` = usage error, `2` = a platform could not be
run. If no platform could run, no report is written and no issue is filed. If some did, the
report is written, says which platform didn't run, is `FAIL`, and the exit code is still `2`.

`phishin_test` runs the Android 17 / API 37 `google_apis` arm64-v8a image (D353); the AVD is machine-local.
`--avd <name>` (or `CCTV_SMOKE_AVD`) makes smoke runs use the `phishin_test` emulator instead of a phone: with no
`emulator-*` attached, `run-smoke.sh` (or `run-android.sh` when run alone) boots that AVD headless (`-no-window -no-audio -no-snapshot-save`,
override the binary with `CCTV_SMOKE_EMULATOR`), waits up to 180 s for `sys.boot_completed` (exit 2 with an
`ERROR:` line otherwise), keeps it running across Android journeys and the sync round trip, and kills it on exit only if it started it. It never falls back to a physical device.

Unattended / gated run (the desktop gate starts it while the beta is in the background):

```
mahler desktop run -- scripts/smoke/run-smoke.sh --tag <tag> --platform both --allow-focus --avd phishin_test
```

When `--allow-focus` is set (including `weekly-smoke.sh` unattended runs) and `mac` is selected, `run-smoke.sh` downloads `CouchTourBeta-<tag>.zip` from that release, quits any running `Couch Tour Beta`, extracts and installs it to `/Applications/Couch Tour Beta.app`, launches it, waits for its window before running `run-mac.sh` (and keeps it running through `sync-roundtrip.sh` when `--platform both`), and quits it on exit. If `CouchTourBeta-<tag>.zip` cannot be downloaded from the release, `mac` is recorded as not-run (`could not download CouchTourBeta-<tag>.zip from release <tag>`) rather than falling back to a stale local install. Interactive runs without `--allow-focus` preserve existing behavior and leave the local Mac install untouched.

**Accessibility permission (unattended runs).** `run-mac.sh` probes System Events access to the beta before any journey. If macOS refuses (`-25211` / `-1719`), it exits 2 with `no Accessibility permission for <process>`, so the report lists Mac under *Platforms that did not run* and no bugs are filed. The process that needs the grant is the one running the job: for the launchd weekly run that is whatever executes `/bin/bash ~/.couch-tour-smoke/run.sh` (grant `/bin/bash`, or the wrapper app that launches it). Add it in System Settings -> Privacy & Security -> Accessibility (use `+`, then Cmd-Shift-G to enter the path), then re-run. Headless test: `bash scripts/smoke/test-preflight-ax.sh`.

### Mini scheduled runner (`launchd`)

`scripts/smoke/weekly-smoke.sh` runs weekly on the Mac mini through Mahler's desktop gate (`mahler desktop run --scheduled`, targeting the `00:00–06:00` local window):

- **Label:** `local.couchtour.weekly-smoke`
- **Schedule:** Weekly (e.g. Sunday/Monday `00:00` local time, inside the `00:00–06:00` desktop-gate window; `weekly-smoke.sh` retries every 15 minutes until `--end-hour 6` if the gate is busy)
- **Wrapper:** `~/.couch-tour-smoke/run.sh` (invokes `scripts/smoke/weekly-smoke.sh` from a clean checkout)
- **Log:** `~/.couch-tour-smoke/logs/weekly-smoke.log`
- **Plist & install:** Place `~/Library/LaunchAgents/local.couchtour.weekly-smoke.plist` and load it with:
  ```bash
  launchctl bootstrap "gui/$(id -u)" ~/Library/LaunchAgents/local.couchtour.weekly-smoke.plist
  ```
- **Report commit & push:** After `run-smoke.sh` completes (even on non-zero exit), `weekly-smoke.sh` commits and pushes only `smoke-reports/<tag>.md` to `origin/main` (never screenshots; rebasing once on rejection, warning on failure without altering `smoke_rc`). The job's git identity and credentials on the mini must be able to push to `main` so CI (`scripts/smoke-nudge.sh`) and `scripts/promote-beta.sh --auto` see the committed report.

Worked example, no device attached (`--build-apk` skips the release download):

```
$ scripts/smoke/run-smoke.sh --tag v0.0-demo --platform android --build-apk
== android: .../scripts/smoke/run-android.sh
ERROR: No Android device attached in 'device' state. adb devices output:\nList of devices attached
No platform could be run; no report written.
  android - No Android device attached in 'device' state. adb devices output:\nList of devices attached
$ echo $?
2
```

### Library journey matching

`bash scripts/smoke/test_mac_library_phishin_playlists.sh` runs the real `mac_run_library_phishin_playlists`
against stubbed accessibility lookups (no app needed) and checks that local-only `library.row.*` ids
yield `SKIP` while a `library.row.account-playlist-*` id yields `PASS`.

### Home sections journey

`bash scripts/smoke/test_home_sections_after_relaunch.sh` runs the real `home-sections-after-relaunch`
journeys (mac and android) against stubbed query layers. `mac::ax_query` prints
`ax_query: walk timed out ...` to stderr when its time budget cuts a walk short, and the mac journey then
fails with "AX walk timed out" instead of "missing". Deep walks (`$DEEP`) get `AX_DEEP_TIMEOUT_MS`
(default 15000; override via the environment). The JXA walk itself is not covered headlessly: it needs a
live Accessibility tree, which CI does not have.

### Report grammar

`report.sh --results <file>... --tag <tag> --out <report.md> [--waive ...] [--not-run ...] [--issue ...]`
is a pure formatter (no app, device, or network) and `test-report.sh` tests it with fixtures in
`testdata/`. The report has exactly one `Tag: <tag>` line, exactly one `Smoke: PASS|FAIL` line,
and `Waived: <id> - <reason>` lines on a `PASS` only. `FAIL` if any journey fails or skips without a
waiver, any platform didn't run, or there are no results. `SKIP` is listed under "Skipped (not
verified)" and blocks `Smoke: PASS` unless waived via `--waive`. Excerpt from `test-report.sh`'s failure fixture:

```
# Smoke report

Tag: v9.99-beta
Smoke: FAIL

1 passed, 1 failed (0 waived), 0 skipped.
```

`check-journeys.sh` fails if `JOURNEYS.md` and a runner's `ALL_JOURNEYS` list disagree.

### Bug filing

Each failing, unwaived journey is filed with `mahler add phish-in` and labelled `mahler` (via
`gh issue edit --add-label`; falls back to `gh issue create` with a loud warning if `mahler`
isn't on `PATH`). The body carries a `smoke-journey:<id>` marker; if an open issue with that
marker exists, `run-smoke.sh` comments on it with the new tag instead of filing a duplicate.
`--no-file-bugs` turns all of this off. The orchestration and bug-filing test needs no hardware
or network: `bash scripts/smoke/test-run-smoke.sh` (covers report grammar, `mahler add` bug filing,
labeling, dedupe, `--no-file-bugs`, and preflight exits).

## Verifying shipped issues (#404)

A shipped issue counts as verified only with a comment citing a beta tag plus evidence (a smoke-report
line, a screenshot or dump, or an owner UAT note).

`verify-comment.sh [--dry-run] <issue> <tag> <evidence...>` posts it in one format: `<issue>` is `346` or
`#346`, `<tag>` looks like `v0.87` or `v0.87-beta`, and `--dry-run` prints the comment instead of posting.
The `<!-- mahler:verified -->` marker on the first line is what tooling looks for. Test:
`python3 scripts/smoke/test_verify_comment.py`.

`run-smoke.sh` lists closed `mahler:verifying` issues without that marker, and `report.sh` renders them in an
`## Unverified shipped issues` table (`Issue | Title | Status | Evidence / Notes`). An issue maps to a journey
when `JOURNEYS.md` mentions its `#N` in that journey, or the journey id appears in its title or body:
`covered` (a mapped journey passed), `still reproduces` (a mapped journey failed; this wins over a pass),
`not covered` (no mapped journey ran). `report.sh --unverified-issues <tsv> [--journeys <md>]` takes the list
from a file so `test-report.sh` can test it headlessly. `run-smoke.sh --auto-verify` (opt-in) then posts a
verification comment on each `covered` issue.

## Two-client sync round trips (#406)

`sync-roundtrip.sh` runs the five `sync` journeys in `JOURNEYS.md` (favorites and In Progress, each
android→mac and mac→android, plus an M3U track like mac→android). `run-smoke.sh --platform both` runs it after both platform runners; skip it
with `--no-sync`. Run it alone: `scripts/smoke/sync-roundtrip.sh --tag <tag> --out <file> [--timeout 30] [--no-reset] [--serial <id>] [--avd <name>]`.

The Mac steps run in the beta's empty test profile (`COUCHTOUR_PROFILE=smoke`), never on its real data,
and the Android side must be an emulator. Without either, all five journeys `SKIP`.

Prerequisites:
- Couch Tour Beta (macOS) running and an Android device with the beta attached (both betas default to the
  isolated staging sync group, D314). `sync-roundtrip.sh` pairs them automatically before the first
  direction (`pair-start` on Mac -> `pair-join` on Android with `CCTV_SMOKE_PAIR_CODE` -> `pair-confirm` on
  both). Any pairing failure causes all directions to `SKIP` with the reason, never `PASS`.
- `wrangler` authenticated, because teardown runs `scripts/smoke-sync-reset.sh --pair-code=<code> --yes` on exit
  (pass or fail). It deletes only the staging group this run created. Without `--pair-code` the script
  empties all of staging, which unpairs every beta.
- `CCTV_SMOKE_SYNC_ARTIST_MAC` (`<backend>.<id>`) and `CCTV_SMOKE_SYNC_ARTIST_ANDROID` (`<artistKey>`): the
  same artist on each platform. Non-secret defaults (`relisten.moe` and `relisten:moe`) live in
  `scripts/smoke/fixtures.env` (override via env or `CCTV_WEEKLY_FIXTURES`). `weekly-smoke.sh` sources
  `fixtures.env` and runs a preflight that exits `3` (`SMOKE FIXTURES INCOMPLETE`) before running smoke
  or promoting if any var in `CCTV_SMOKE_REQUIRED_FIXTURES` is empty; `CCTV_SMOKE_PAIR_CODE` is
  populated automatically by `sync-roundtrip.sh` and is never set in `fixtures.env`.
- Favorites need no control hooks: both runners tap the star on the artist's row in the Artists list
  (`artists.favorite.<backend>.<id>` on Mac, `artists.favorite.<artistKey>` on Android; Android scrolls to it, up
  to `CCTV_SMOKE_ANDROID_MAX_SCROLLS`, default 40).
- In Progress seed and clear controls (#1068, required by `weekly-smoke.sh` preflight in `fixtures.env`):
  `CCTV_SMOKE_ANDROID_PROGRESS_SEED_TAG="show.play"`, `CCTV_SMOKE_ANDROID_PROGRESS_CLEAR_TAG="home.section.in-progress.clear"`,
  `CCTV_SMOKE_MAC_PROGRESS_SEED_ID="show.play"`, and `CCTV_SMOKE_MAC_PROGRESS_CLEAR_ID="home.in_progress.clear"`.
  When `show.play` is not already on screen, `progress-start` opens a show from Home (`home.section.next-tour-stops.row.` /
  `home.next_tour_stops.chip`, falling back to `home.section.discover.row.` / `home.discover`) before tapping `show.play`.
  For `progress-clear`, Android long-presses `home.section.in-progress.row.` to open the `DropdownMenu` before tapping
  `home.section.in-progress.clear`, and Mac clicks `home.in_progress.menu` before triggering `home.in_progress.clear`
  (or `AXMenuItem` title `"Remove from in progress"`).
- Track likes need no hooks: both runners open the public M3U fixture (`SMOKE_M3U_URL` in `lib.sh`, override
  with `CCTV_SMOKE_M3U_URL`) through Library → Open URL and use the player heart; the Library row id carries
  `sha256(url)`, so the runners look for that exact source. The same fixtures drive the
  `open-url-plays-external` and `track-like-external` journeys (`CCTV_SMOKE_ARCHIVE_URL` for the archive.org item).

Each runner exposes its half through `--sync-step pair-start|pair-join|pair-confirm|favorite-add|favorite-remove|
favorite-present|favorite-absent|progress-start|progress-clear|progress-present|progress-absent|like-add|
like-ensure-absent|like-present` (exit 0 satisfied, 3 timed out, 4 control or fixture unavailable, 2 preflight).
Results are per direction under platform `sync`: a timeout is `FAIL` on the asserting direction, so
`favorite-syncs-*` fails until #351 lands. The orchestration test needs no hardware or network:
`bash scripts/smoke/test_sync_roundtrip.sh`.
