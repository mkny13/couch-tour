# #864 parent verification evidence

Tested `main` SHA: `6fdb94a6541e0aeaaeb00bbebec053194992f53a` (this worktree's HEAD == origin/main).

## 1. Children merged, CI

| Child | PR | Merge SHA | Merged (UTC) | Checks |
|---|---|---|---|---|
| #866 Part A | #875 | `6fdb94a` | 2026-12-01 23:38 | all pass except `sync-audit` |
| #868 Part B | #873 | `527ad57` | 2026-12-01 22:52 | all pass except `sync-audit` |
| #867 Part C | #874 | `456bfe9` | 2026-12-01 23:15 | all pass except `sync-audit` |

`macos-build`, `macos-test`, `xcuitest-count`, `test`, `shellcheck`, `appcast`, and the rest all passed on each PR.

`sync-audit` failure (`gh run view 46769980522 --log-failed`): the job's "real sync backend directory" step reports an unapproved HIGH advisory
GHSA-37g9-w4hg-h9qr in `ws` (memory exhaustion DoS), reached through `miniflare` -> `wrangler` / `@cloudflare/vitest-plugin`. That is a `sync/` npm dependency advisory.
The three PRs touch only `macos/` Swift files (plus one generated `Package.resolved`), so the failure is unrelated to them. Recent `main` also shows a failing sync workflow (`Deploy sync backend`, a42d2f0). Follow-up (outside this issue's scope): bump or allowlist the `ws` advisory.

## 2. Body lengths on main (brace-matched, `var body` line through matching `}`)

| View | File | Lines | Count |
|---|---|---|---|
| SidebarView | macos/CouchTour/SidebarView.swift | 17-36 | 20 |
| SyncView | macos/CouchTour/SyncView.swift | 20-88 | 69 |
| TourPickerSheet | macos/CouchTour/Browse/TourPickerSheet.swift | 23-78 | 56 |
| CouchTourApp | macos/CouchTour/CouchTourApp.swift | 26-49 | 24 |
| CastRoutePickerMenu | macos/CouchTour/CastRoutePicker.swift | 40-74 | 35 |
| LocalPlaylistView | macos/CouchTour/LocalPlaylistView.swift | 33-56 | 24 |

All are ≤ 80.

## 3. Structural-only review

Method: `git show --stat` plus a stripped-line multiset diff (`git diff -U0 <merge>^ <merge> -- macos/CouchTour`) listing every line present only in the old or only in the new version.

- **527ad57 (#873)**: touches only `CastRoutePicker.swift` and `SyncView.swift`; no new files. Only-new lines are new `private var ...Section: some View` declarations, `@ViewBuilder`, and call sites. The single old-only line is `if player.isCasting, let deviceName = player.castDeviceName {`. It became `if player.isCasting, player.castDeviceName != nil {`, with `if let deviceName = player.castDeviceName {` rebound inside `castingBlock`. That is the one non-mechanical hunk. It is semantically equivalent, because the same optional gates the same content.
- **456bfe9 (#874)**: touches only `TourPickerSheet.swift` and `LocalPlaylistView.swift`; no new files. New lines are subview properties (`currentPreferenceSection`, `yearSection`, `tourSection`, `content`, `toolbarContent`). `.toolbar {` became `.toolbar { toolbarContent }`, with `@ToolbarContentBuilder` added.
- **6fdb94a (#875)**: touches `CouchTourApp.swift` and `SidebarView.swift`; no new files. New lines are `commands`, `settingsScene`, `primaryNavigation`, `favoriteArtistsSection` and `syncFooter` properties. It also changes `macos/Packages/CouchTourKit/Package.resolved`, a SwiftPM-generated `originHash` only, no pins. That is outside the six named files but not code.
- No string literals, accessibility identifiers, modifiers, bindings or actions appear on either side of any diff beyond the moves listed above.

## 4. Gates (on main 6fdb94a, this worktree)

- `swift test --package-path macos/Packages/CouchTourKit`: exit 0, `Executed 579 tests, with 0 failures`.
- `cd macos && xcodegen generate && xcodebuild -project CouchTour.xcodeproj -scheme CouchTour -configuration Debug -destination 'platform=macOS' build`: exit 0, `** BUILD SUCCEEDED **`; CouchTourKit resolved from this worktree (`.../876-run16253/macos/Packages/CouchTourKit`).
- `macos/scripts/check-ax-ids.sh`: exit 0, `All AXIdentifiers are referenced.`
