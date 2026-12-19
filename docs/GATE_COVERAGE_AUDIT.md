# Shipped-Artifact Gate Coverage Audit

- **Date:** 2026-12-15
- **Commit audited:** `d9207a4fbe11e450310fa8b65364be004729247e`
- **Issue:** [#1126](https://github.com/mkny13/couch-tour/issues/1126)

## Verify contract & effective `verify` command

- **Effective `verify` (`.mahler/project.toml:2` / run config):**
  ```bash
  JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home" ./gradlew testDebugUnitTest && swift test --package-path macos/Packages/CouchTourKit
  ```
- **Repo `verify` contract (`CLAUDE.md:12-15`, `AGENTS.md:12-15` "Run before every push"):**
  Identical string:
  ```bash
  JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home" ./gradlew testDebugUnitTest && swift test --package-path macos/Packages/CouchTourKit
  ```

### What each half compiles
1. `./gradlew testDebugUnitTest` (`app/build.gradle.kts:80-111`):
   - Compiles the Android `:app` module (which includes phone UI, Google TV `TvMainActivity` per D233, and Android Auto `PlaybackService`) in the **`debug`** buildType only, with default `applicationId = "dev.mike.couchtour"` and staging `SYNC_BASE_URL` (`https://couch-tour-sync-staging.mkastellec.workers.dev`).
   - Does **not** pass `-PsyncProd=true` (production sync URL), does **not** pass `-PsideInstall=true` (`.beta` applicationId suffix, `-beta` version suffix, `Couch Tour Beta` label, `ic_launcher_beta` icon), does **not** assemble an APK (`assembleDebug`), and does **not** compile the `release` buildType (`isMinifyEnabled = true`, `isShrinkResources = true`, ProGuard in `app/build.gradle.kts:112-127`).
2. `swift test --package-path macos/Packages/CouchTourKit` (`macos/Packages/CouchTourKit/Package.swift`):
   - Compiles and unit-tests the `CouchTourKit` SwiftPM library in **Debug** configuration only.
   - Does **not** compile `CouchTourKit` in Release configuration (`swift build -c release`), and does **not** compile either macOS app target (`CouchTour` or `CouchTourBeta` in `macos/project.yml`).

## PR CI vs. post-merge / release-only workflows

### PR CI workflows (`pull_request` trigger)

| Workflow | Trigger & path filter | Required check? (`scripts/apply-branch-protection.sh:21`) | Conditional? |
|---|---|---|---|
| `.github/workflows/test.yml` | `pull_request` (no `paths:` filter) + `workflow_dispatch` | **Yes** (`contexts: ["test"]`) | No — runs on every PR |
| `.github/workflows/checks.yml` | `pull_request` (no `paths:` filter) + `workflow_dispatch` | No | Non-required status check (runs on every PR) |
| `.github/workflows/macos-tests.yml` | `pull_request` with `paths: ["macos/**", ".github/workflows/macos-tests.yml"]` + `workflow_dispatch` | No | **Conditional** — skipped on any PR that does not touch `macos/**` or `.github/workflows/macos-tests.yml` (e.g. `sync/**`, `scripts/**`, `docs/**`), and not required by branch protection |

### Non-PR workflows (post-merge, release-only, scheduled, or issue-triggered)
These do **not** gate PRs:
- `.github/workflows/build-debug-apk.yml` — `push: main` (path-filtered) and `workflow_dispatch` (`scripts/cut-beta.sh`, `scripts/promote-beta.sh`)
- `.github/workflows/macos-release.yml` — `release: [published]` and `workflow_dispatch` (`scripts/cut-beta.sh`, `scripts/promote-beta.sh`)
- `.github/workflows/sync-deploy.yml` — `push: main` (`paths: ["sync/**"]`) and `workflow_dispatch`
- `.github/workflows/appcast-check.yml` — `push: main` (`check_appcast.py` / workflow), `schedule`, `workflow_dispatch`
- `.github/workflows/beta-guard.yml` — `schedule`, `workflow_dispatch`
- `.github/workflows/weekly-smoke.yml` — `schedule`, `workflow_dispatch`
- `.github/workflows/contract-check.yml` — `schedule`, `workflow_dispatch`
- `.github/workflows/expand-in-app-report.yml` — `issues: [opened]`, `workflow_dispatch`

## Artifacts × Gates

| Artifact / target | `verify` | PR CI | `release-only` (or post-merge deploy) |
|---|---|---|---|
| **Android prod APK** (`dev.mike.couchtour`, `couch-tour-<tag>.apk`; includes Google TV `TvMainActivity` per D233 & Android Auto) | **Partial** — `.mahler/project.toml:2` runs `./gradlew testDebugUnitTest` (compiles `:app` debug sources/tests against staging `SYNC_BASE_URL`; does not assemble APK or pass `-PsyncProd=true` or compile `release` buildType) | **Partial** — `.github/workflows/test.yml:42` (required `test` check, all PRs) runs `./gradlew testDebugUnitTest` (no APK assembly, no `-PsyncProd=true`); `.github/workflows/test.yml:57` runs `scripts/test_prod_apk_sync_url.sh` (grep guard on `build-debug-apk.yml` only) | `.github/workflows/build-debug-apk.yml:114` runs `./gradlew assembleDebug -PsyncProd=true -PversionName="$RELEASE_TAG"` (triggered by `scripts/promote-beta.sh:262-267` or `push: main` without `side_install`). Note: Gradle `release` buildType (`app/build.gradle.kts:112-127`) is never built anywhere |
| **Android beta / side-install APK** (`dev.mike.couchtour.beta`, `couch-tour-<tag>.apk`; includes Google TV `TvMainActivity` per D233) | **uncovered** — `.mahler/project.toml:2` runs `./gradlew testDebugUnitTest` without `-PsideInstall=true`, so `.beta` suffix, `Couch Tour Beta` label, and `ic_launcher_beta` are not exercised | **uncovered** — `.github/workflows/test.yml:42` runs `./gradlew testDebugUnitTest` without `-PsideInstall=true` and never runs `assembleDebug -PsideInstall=true` | `.github/workflows/build-debug-apk.yml:114` runs `./gradlew assembleDebug -PsideInstall=true -PversionName="$RELEASE_TAG"` (triggered by `scripts/cut-beta.sh:78-82`) |
| **macOS `CouchTour` app target** (`dev.mike.couchtour.mac`, `CouchTour-<tag>.zip`, `macos/project.yml:25-81`) | **uncovered** — `.mahler/project.toml:2` runs `swift test --package-path macos/Packages/CouchTourKit` only, never `xcodebuild` on the app target | **Conditional & Debug-only** — `.github/workflows/macos-tests.yml:60,64,70,74` runs `xcodegen generate`, `xcodebuild -project CouchTour.xcodeproj -scheme CouchTour -configuration Debug -destination 'platform=macOS' build CODE_SIGNING_ALLOWED=NO`, `CouchTourTests`, and `CouchTourUITests`. Skipped on PRs not touching `macos/**` or `.github/workflows/macos-tests.yml`, not required in `scripts/apply-branch-protection.sh:21`, and never builds `-configuration Release` | `.github/workflows/macos-release.yml:41,94-98` runs `xcodegen generate` and `xcodebuild -project CouchTour.xcodeproj -scheme CouchTour -configuration Release -destination 'platform=macOS' ... build` (triggered by `scripts/promote-beta.sh:270-273` or `release: [published]`) |
| **macOS `CouchTourBeta` app target** (`dev.mike.couchtour.mac.beta`, `CouchTourBeta-<tag>.zip`, `macos/project.yml:88-138`) | **uncovered** — `.mahler/project.toml:2` runs `swift test --package-path macos/Packages/CouchTourKit` only | **uncovered** — `.github/workflows/macos-tests.yml:62-74` only builds/tests `-scheme CouchTour`; `-scheme CouchTourBeta` (`SWIFT_ACTIVE_COMPILATION_CONDITIONS: "BETA"`, `#if BETA` paths, `AppIcon-Beta`) is never built on PRs | `.github/workflows/macos-release.yml:81-85,94-98` runs `xcodebuild -project CouchTour.xcodeproj -scheme CouchTourBeta -configuration Release -destination 'platform=macOS' ... build` (triggered by `scripts/cut-beta.sh:90-92`) |
| **`CouchTourKit` Swift package** (`macos/Packages/CouchTourKit/Package.swift`) | **Covered (Debug)** — `.mahler/project.toml:2` runs `swift test --package-path macos/Packages/CouchTourKit` | **Conditional** — `.github/workflows/macos-tests.yml:34,39,46-47` runs `swift test --package-path macos/Packages/CouchTourKit`, `swift build -c release --package-path macos/Packages/CouchTourKit`, and `swift package resolve` + `git diff --exit-code -- Package.resolved`. Skipped on PRs not touching `macos/**` or `.github/workflows/macos-tests.yml`; non-required in `scripts/apply-branch-protection.sh:21` | Built as a SwiftPM dependency of `CouchTour` / `CouchTourBeta` in `.github/workflows/macos-release.yml:94-98` (Release) |
| **Sync Worker** (`sync/`, `couch-tour-sync` & `couch-tour-sync-staging`, `sync/wrangler.toml`) | **uncovered** — `.mahler/project.toml:2` does not run `sync/` typecheck or Vitest tests | **uncovered (build/tests)** — `.github/workflows/checks.yml:98` runs `scripts/checks/check-sync-audit.sh` (dependency audit only) and `.github/workflows/test.yml:65` runs `scripts/test_sync_schema_changed.sh` (diff-helper shell test only). Neither `npm run typecheck` nor `npm test` runs on any PR | `.github/workflows/sync-deploy.yml:42-45,61,68-89,100` (post-merge `push: main` on `sync/**` & `workflow_dispatch`) runs `npm ci`, `npm run audit`, `npm run typecheck`, `npm test`, `npm run deploy:staging`, staging `/health` + `/pair/start` -> `/pair/claim` smoke test, and `npm run deploy` |
| **Sync D1 schema migrations** (`sync/schema.sql`) | **uncovered** — `.mahler/project.toml:2` does not run `wrangler d1 execute` or `sync/` Miniflare D1 tests | **uncovered** — no PR workflow runs `sync/` Vitest tests (Miniflare D1) or `npm run db:migrate:local`; `.github/workflows/test.yml:65` only tests the `sync-schema-changed.sh` diff helper | `.github/workflows/sync-deploy.yml:52-56,91-95` runs `npm run db:migrate:staging` and `npm run db:migrate:remote` when `../scripts/sync-schema-changed.sh` outputs `true` |
| **Sparkle appcast feeds** (`appcast.xml`, `appcast-beta.xml` on `appcast` branch) | **uncovered** — `.mahler/project.toml:2` does not run appcast validator or publish tests | **Scripts only (feed generation n/a on PRs)** — `.github/workflows/checks.yml:68` runs `scripts/checks/test_check_appcast.sh` (`check_appcast.py` self-test) and `.github/workflows/test.yml:68` runs `bash scripts/test_publish_appcast.sh` (headless bare-repo test of `scripts/publish-appcast.sh`). Live feed generation requires release zips | `.github/workflows/macos-release.yml:148-165` runs `generate_appcast`, `python3 -I scripts/checks/check_appcast.py check`, and `scripts/publish-appcast.sh`; `.github/workflows/appcast-check.yml:41-61` repairs/checks `origin/appcast` daily |

## Release-only compilation

The following shipped artifacts or build configurations are compiled/executed **for the first time** after merge or at release time:

1. **Sync Worker (`sync/`) & D1 schema (`sync/schema.sql`)** — `npm run typecheck` (`tsc --noEmit`) and `npm test` (`vitest run` against Miniflare D1) only run in `.github/workflows/sync-deploy.yml:44-45` on `push: main` (post-merge) and `workflow_dispatch`.
2. **macOS `CouchTourBeta` app target (`macos/project.yml:88-138`)** — `-scheme CouchTourBeta` (with `SWIFT_ACTIVE_COMPILATION_CONDITIONS: "BETA"`, `#if BETA` code paths, and `AppIcon-Beta`) is only compiled in `.github/workflows/macos-release.yml:81-85,94-98`.
3. **macOS `CouchTour` Release configuration (`macos/project.yml:25-81`)** — `-scheme CouchTour -configuration Release` is only compiled in `.github/workflows/macos-release.yml:94-98` (PR CI in `macos-tests.yml:64` builds `Debug` only).
4. **Android beta APK (`-PsideInstall=true`) and prod APK packaging (`assembleDebug -PsyncProd=true`)** — APK assembly, manifest placeholder substitution (`appLabel`, `ic_launcher_beta`), and `applicationIdSuffix = ".beta"` are only compiled in `.github/workflows/build-debug-apk.yml:100-114`.

## Gaps and issues

| Gap | Existing / filed issue | Summary |
|---|---|---|
| `sync/` `typecheck` and `vitest` tests not run on PRs | [#1127](https://github.com/mkny13/couch-tour/issues/1127) | `checks.yml` only runs `check-sync-audit.sh`; `npm run typecheck` and `npm test` only run post-merge in `sync-deploy.yml`. |
| macOS `CouchTourBeta` target not built on PRs | [#1128](https://github.com/mkny13/couch-tour/issues/1128) | Follow-up to closed [#402](https://github.com/mkny13/couch-tour/issues/402): `macos-tests.yml` builds `-scheme CouchTour` only, omitting `-scheme CouchTourBeta` (`#if BETA`). |
| macOS `CouchTour` app target not built in `Release` on PRs (plus path-filtered/non-required `macos-tests.yml`) | [#1129](https://github.com/mkny13/couch-tour/issues/1129) | Follow-up to [#946](https://github.com/mkny13/couch-tour/issues/946) (which added `swift build -c release` for `CouchTourKit` only): `macos-tests.yml:64` builds `-configuration Debug` only, and skips PRs outside `macos/**`. |
| Android beta (`-PsideInstall=true`) and prod (`-PsyncProd=true`) APKs not assembled on PRs | [#1130](https://github.com/mkny13/couch-tour/issues/1130) | `test.yml:42` runs `testDebugUnitTest` without `-PsideInstall=true` or `-PsyncProd=true` and never runs `assembleDebug`. |

## Proposed `verify` change (owner decision)

`~/.mahler/config.toml` was **not** modified.

- **Recommended `verify` string** (adds fast `sync/` typecheck + Vitest/Miniflare D1 tests, which take a few seconds locally when `sync/node_modules` is present, while keeping heavy `xcodebuild` / `assembleDebug` variants in PR CI via `#1128`, `#1129`, `#1130`):
  ```toml
  fast = 'JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home" ./gradlew testDebugUnitTest && swift test --package-path macos/Packages/CouchTourKit && (cd sync && npm run typecheck && npm test)'
  ```
- **Alternative:** Keep `verify` unchanged if `sync/` `node_modules` is not guaranteed in every worktree, and rely on [#1127](https://github.com/mkny13/couch-tour/issues/1127) to gate `sync/` in PR CI.
