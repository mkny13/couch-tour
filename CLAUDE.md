# Couch Tour

Unofficial native client for [phish.in](https://phish.in) and Relisten's catalog.
- **Android**: Kotlin, Jetpack Compose, Media3, Room.
- **macOS**: Swift, SwiftUI, AVFoundation, GRDB.
- **Sync**: `sync/`, Cloudflare Worker + D1 backend.

See [README.md](README.md) (overview), [DECISIONS.md](DECISIONS.md) (architecture log), and [ROADMAP.md](ROADMAP.md) (backlog).

## Verification

Run before every push:
```bash
JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home" ./gradlew testDebugUnitTest && swift test --package-path macos/Packages/CouchTourKit
```

## Building (Android)

**Java on `PATH` is absent; require Android Studio's bundled JDK:**
```bash
JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home" ./gradlew testDebugUnitTest
```
Tests are local (Robolectric + MockWebServer); run after any change.

- **Cutting a beta release:** Dispatches `.github/workflows/build-debug-apk.yml` with `side_install: true` (`dev.mike.couchtour.beta`) and `prerelease: true`. Wrapper: `scripts/cut-beta.sh "notes"`. Betas are cut on-demand for ad hoc side-install testing or automatically by the weekly smoke runner when app code changed; cutting a beta is no longer required at the end of every batch. The script blocks on both runs and exits 1 with a `MAC BUILD FAILED` / `ANDROID BUILD FAILED` log-tail block if either fails (`--no-watch` to skip); the daily beta guard also files a `Mac build missing:` issue for pre-releases newer than the last `CouchTour*-vX.Y.zip`. Tests: `python3 scripts/test_cut_beta.py`, `python3 scripts/test_beta_guard.py`.
- **Promoting beta to production:** Automated without human gates, strictly gated on a passing smoke report for that exact tag at `smoke-reports/<tag>.md` (`Tag: <tag>`, `Smoke: PASS`, optional `Waived:` lines; D342, D348, issue #251). With no passing report, nothing is promoted and the beta stays a beta. Rebuilds from that beta tag, setting `prerelease=false` and `side_install=false` (`dev.mike.couchtour`). Wrapper: `scripts/promote-beta.sh [--auto | <beta-tag> [<next-tag>] ["notes"]]`. Manual bypass `--force-no-smoke` appends a record to `smoke-reports/.forced-promotions.log` (never used by automated flows). Tests: `bash scripts/test_promote_beta.sh`.
- **Beta promotion guard:** Daily CI cron (`.github/workflows/beta-guard.yml`) checks the beta/production gap and files or updates one issue when the gap passes 7 days. Flags only — promotion remains an explicit human decision.
- **Weekly smoke check & runner:** Weekly CI cron (`.github/workflows/weekly-smoke.yml`) runs `scripts/smoke-nudge.sh` to flag when the newest beta lacks a passing smoke report, filing or updating a rolling `Smoke run due: <tag>` issue. On the mini, `scripts/smoke/weekly-smoke.sh` schedules execution between 00:00 and 06:00 through Mahler's desktop gate (`mahler desktop run --scheduled`); if app code changed since the last `vX.Y` tag, it cuts a beta first, runs smoke tests, and auto-promotes to production if the smoke report passes. Tests: `bash scripts/test_smoke_nudge.sh`, `bash scripts/smoke/test_weekly_smoke.sh`.
- **Google TV:** The TV surface (`TvMainActivity`) is a second Activity in this same `:app` module, not a separate module (D233). It builds and installs from the same `assembleDebug` / `installDebug`, and `app/src/main/AndroidManifest.xml` carries both launcher entries, so manifest edits affect phone and TV together.

## Building (macOS)

- **CouchTourKit package:** `cd macos/Packages/CouchTourKit && swift test`. If it fails with `__allocating_init`, Xcode itself (not just Command Line Tools) is required (D115).
- **App target:** Regenerate project with `cd macos && xcodegen generate`, then build:
  ```bash
  xcodebuild -project CouchTour.xcodeproj -scheme CouchTour -configuration Debug -destination 'platform=macOS' build
  ```
- **Install & Relaunch:** `macos/scripts/install.sh` (builds, ad-hoc signs, installs to `/Applications`, relaunches).

### Accessibility checks (macOS)
Dump the running beta's accessibility tree (bounded, identifier-scoped): `scripts/smoke/ax-tree.sh`

### Smoke journeys (Mac + Android)
Run the journeys against the installed beta (natural step after `scripts/cut-beta.sh`; needs the Mac beta running and/or an adb device):
```bash
scripts/smoke/run-smoke.sh --tag <beta-tag> [--platform mac|android|both] [--no-file-bugs]   # --help for all flags
```
Writes `smoke-reports/<tag>.md` (the promotion gate reads it) and files a `mahler`-labelled issue per failing journey. Unattended (desktop-gated) runs add `--allow-focus` (Mac) and `--serial <id>` (Android); a tag run downloads that release's `couch-tour-<tag>.apk` unless `--apk <path>` or `--build-apk` is given:
```bash
mahler desktop run -- scripts/smoke/run-smoke.sh --tag <tag> --platform both --allow-focus --serial emulator-5554
```
Exit codes: `0` ran and reported, `1` usage, `2` a platform couldn't run (no device/app; never a PASS). Headless checks, no app needed: `scripts/smoke/test-report.sh`, `scripts/smoke/check-journeys.sh`, `scripts/smoke/test-run-smoke.sh`. Details: `scripts/smoke/README.md`.

### Verifying shipped issues
A shipped issue (merged, still labelled `mahler:verifying`) counts as verified only with a comment citing a beta tag plus evidence: a smoke-report line (`smoke-reports/<tag>.md`), a screenshot or dump, or an owner UAT note. Post it in the standard format (carries the `<!-- mahler:verified -->` marker):
```bash
scripts/smoke/verify-comment.sh [--dry-run] <issue> <tag> <evidence...>
```
Each smoke report lists the unverified shipped issues as covered / not covered / still reproduces; `run-smoke.sh --auto-verify` posts the comment for the covered ones. Headless test: `python3 scripts/smoke/test_verify_comment.py`.

### macOS UI tests (XCUITest)
Regenerate the Xcode project, then run the deterministic app-target UI suite:
```bash
cd macos && xcodegen generate && xcodebuild -project CouchTour.xcodeproj -scheme CouchTour -destination 'platform=macOS' test -only-testing:CouchTourUITests
```

## Building (sync backend)

`sync/` is a Cloudflare Worker + D1 service (`https://couch-tour-sync.mkastellec.workers.dev`).
- **Local dev:** `cd sync && npm install && npm run db:migrate:local && npm run dev` (runs local D1 at `http://localhost:8787`).
- **Typecheck:** `cd sync && npm run typecheck`.
- **Tests:** `cd sync && npm test` (18 tests, real Miniflare D1, not a mock). CI runs typecheck and tests before any deploy.
- **Deployments:** Never deploy by hand. `.github/workflows/sync-deploy.yml` deploys to staging, runs smoke tests, applies migrations, and promotes to prod on push to `main` for `sync/**`. Dispatch on demand with `gh workflow run sync-deploy.yml`.

## Names that look wrong and are not

Renamed from "Phish.in for Android" to "Couch Tour" (`c2b99e2`) for user-facing UI only. Do not rename internal names:
- `"phishin.db"` & `"phishin_auth"`: On-disk names (both Android and macOS at `~/Library/Application Support/dev.mike.couchtour/phishin.db`). Renaming orphans listening history and auth.
- `PhishInApi`: Client for upstream phish.in service.
- `PhishInDb`: Anchors Room schema export path (`app/schemas/dev.mike.couchtour.PhishInDb/`).
- References and attributions to phish.in in code, docs, and API endpoints are required and correct.

## Room migrations

The `progress` table stores listening history. Destructive migrations are never permitted.
- `PhishInDb` is declared in `app/src/main/java/dev/mike/couchtour/Progress.kt`, alongside the tables it manages. Add `MIGRATION_n_n+1` there and register in `addMigrations(...)`.
- Bump DB `version`, commit generated schema JSON in `app/schemas/dev.mike.couchtour.PhishInDb/`, and test in `MigrationTest.kt`.

## Project conventions

- **DECISIONS.md:** Recent entries only; older ones (up to ~D266) live in `docs/decisions/DECISIONS-ARCHIVE.md`, so grep both. Log decisions sequentially with `Dnnn` IDs. When reversing a decision, append a new entry marking the prior one superseded rather than rewriting history.
- **ROADMAP.md:** Track backlog features and open questions.
- **Comments:** Explain *why*, not *what*.
- **README.md:** Update test counts when adding or removing tests.
- **UAT.md:** Record items requiring human verification (`scripts/uat-server.py`). Items marked "needs work" are active bug reports.

## Escaped bugs

A bug fix isn't done until the issue's *Check that now catches it* names a check that exists in the repo (a test, CI step, lint, or smoke journey under `scripts/smoke/`), or states why none is feasible.
The fix's PR adds that check or points to it. Fill in *Escape cause* too, so the same class stops recurring.

## Accessibility identifiers

macOS identifiers follow the naming convention `<surface>.<element>[.<variant>]` (lower-case, dot-separated).
They are declared in `macos/CouchTour/AXIdentifiers.swift` and verified by `macos/scripts/check-ax-ids.sh` to prevent orphaning during view renames or deletions.

## Working under Mahler

Mahler (`~/Mahler`) conducts coding agents through the issue backlog.

### Interactive sessions (working on an issue by hand)

If you are a chat session (not an autonomous Mahler run), take part in the lease protocol (DESIGN D6).
**Every change starts from an issue.** If there isn't one, file it (`mahler add phish-in "title"`)
before you write code; phish-in only sees issues labelled `mahler` (`gh issue edit N -R mkny13/couch-tour --add-label mahler`).

```bash
mahler claim phish-in#12        # before you start. If an agent held it, you win and it hands over
mahler heartbeat phish-in#12    # while working (leases lapse after 30 min idle)
mahler ship phish-in#12         # when it's pushed: the conductor opens/watches the PR and merges it
mahler release phish-in#12      # when you stop without finishing
```

**Finish every task one of two ways**, never by leaving a PR open:
1. **`mahler ship phish-in#N [--pr X]`** (the default). Run it after you push. The conductor watches CI and merges on green (D18). It adds `Fixes #N` to the PR if missing, and releases your claim.
2. **Merge it yourself**, following the repo's by-hand merge protocol. Put `Fixes #N` in any PR you open.

Work in your own worktree on branch `mahler/<N>-short-slug`, never by switching branches in the primary checkout. Other sessions share it.

### Autonomous runs (Mahler issue build agents)

If you are running as an autonomous build agent (`MAHLER_ISSUE` set):
- **Worktrees & Branches:** Mahler owns worktrees and branches. Work on branch `mahler/<N>-short-slug`. Never run `git worktree add/remove`, `git reset`, or `git checkout -b`. Stay within your assigned worktree.
- **Workflow:** Implement, verify, commit, and push to your branch. Your job ends at the push — do not open PRs, watch CI, or comment on issues. The conductor opens, reviews, and merges their PR (D18).
- **Status Lines:** End final agent response with exactly one status line:
  `STATUS: DONE <summary>` / `STATUS: NEEDS-YOU <question> [OPTIONS: ...]` / `STATUS: BLOCKED <reason>` / `STATUS: YIELDED <handoff>`.
- **Decision IDs:** Allocate sequential IDs with `mahler next-id <project> <prefix>` (e.g. `mahler next-id couch-tour D`). Do not manually grep `DECISIONS.md`.
- **Android SDK:** Fresh worktrees require:
  ```bash
  echo "sdk.dir=$HOME/Library/Android/sdk" > local.properties
  ```
- **macOS Build Hazards:**
  - `macos/CouchTour.xcodeproj` may be a symlink to the main checkout. Remove symlink before running `xcodegen generate`.
  - Ensure `xcodebuild` resolves local `CouchTourKit` from the worktree, not the main checkout.
  - `swift test` covers `CouchTourKit` package only; app UI coverage lives in `CouchTourUITests` (`xcodebuild ... -only-testing:CouchTourUITests`).

## Session continuity (primary checkout only)

For primary checkout (`/Volumes/ExtSSD160/scripts/phish-in-app`) only:
- Start session: `pickup`. Pause/end: `handoff`. Never cold-resume without `pickup`.
- `TASKS.md` tracks primary checkout state (`## Now` scanned by portfolio tooling).

## Publishing constraints

- **Brand & Title:** Unofficial client. Keep the band name out of the store title (trademark); descriptive use in description is permitted.
- **Scrobbling:** No built-in Last.fm scrobbler; preserve MediaSession metadata for the official Last.fm app.
- **License:** PolyForm Noncommercial 1.0.0 (source available, not OSI open source).

## Finishing a task
When you finish a build or any multi-step task, end your final message with a "Manual steps for the owner" section: a numbered list of anything Mike still has to do (commit, push, deploy, decide, test), or "None".
