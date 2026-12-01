# macOS codebase health (#860, part of #856)

Scope: `macos/CouchTour` (app target) and `macos/Packages/CouchTourKit`. Second written pass; it diffs against the #489 report (part of #487). Line numbers are as of the commit that adds this file.

## Leaks

Searched `macos/` for `FileHandle`, `fopen`, `URLSession(`, `DatabaseQueue(`/`DatabasePool(`, `NotificationCenter` observers, KVO, `addPeriodicTimeObserver`/`addBoundaryTimeObserver`, `Timer`, Combine `sink`, and stored `Task`s.

| Finding | Where | Result |
|---|---|---|
| `AVPlayerItemFailedToPlayToEndTime` block observer never removed | `Player.swift:696` (added), `deinit` | **Fixed**: removed in `deinit` |
| `levelingTask` not cancelled when `Player` goes away | `Player.swift:162`, `:1002` (uses `[weak self]`, so not a retain cycle) | **Fixed**: cancelled in `deinit` |
| AVPlayer periodic time observer | `Player.swift:705` (added), `deinit` (removed) | Paired; ok |
| KVO (`currentItem`, `rate`, item `status`) | `Player.swift:149-154`, `:676`, `:679`, `:771` | Held as `NSKeyValueObservation`; ok |
| Combine sinks | `Player.swift:181,184`, `AppModel.swift:100` | Stored as `AnyCancellable`, `[weak self]`; ok |
| `FileHandle` | `DiagnosticsLog.swift:151`, `:207` | Both closed by `defer`; ok |
| `DatabaseQueue(` | `ProgressStore.swift:137,143`, `LocalPlaylist.swift:89` | One long-lived queue (shared with `LocalPlaylistStore`) plus in-memory test helpers; ok |
| `URLSession(` (non-shared) | none | Nothing to fix |
| `CastClient` heartbeat / clip-status tasks | `CastClient.swift:240`, `:277` | `[weak self]`; ok |
| `SyncSession.pushTask` | `Sync.swift:698-712` | Cancelled on each new request; ends on its own; ok |
| Fire-and-forget `Task { }` in views | `HomeView`, `SearchView`, `SyncView`, ... | Short-lived; ok |

No regression test added for the two `deinit` fixes (the task forbids test changes here; `Player` is app-lifetime so the leak is theoretical). Not filed separately: `Player` has no test seam for deallocation.

## Dead code

Re-checked every `func`, `static let`/`var` and type in the files listed in #860 (Player, HomeView, SearchView, LocalPlaylistsView, PublicPlaylistsView, ShowDetailView, AXIdentifiers, Catalog, RelistenAPI, Sync, Diagnostics) by grepping its name across `macos/`. Every declaration has at least one caller outside its own declaration, so nothing was removed. `macos/scripts/check-ax-ids.sh` passes ("All AXIdentifiers are referenced"). `UITestHarnessView.swift` is used by the UI tests and left alone.

Items the #489 report called out:

- Everything #489 removed still has zero matches under `macos/` (`InlineErrorView`, `NavigationTile`, `DisclosureChevron`, `cardSurface`, `playNextTourStop`, `dismissPostShowPrompt`, `createStopPacket`, `loadWaveform`).
- `PlayerController.postShowPrompt` (left open in #492) is now gone from the code; nothing to do.
- Deprecated-API usage is out of scope for this pass.

## Complexity

Ranked by line count of `func`, `var body` and `some View` computed properties (brace-matched).

Split (structural only, no UI or behavior change):

- `SearchView.swift` `var body` (255 lines → ~25): extracted `queryHeader`, `stagelightHairline`, `searchTabs(_:)`, `filterChips`, `columnHeaders`, `resultsList(_:)`.
- `LocalPlaylistsView.swift` `tableRow` (102 → ~50): extracted `libraryNameButton`, `libraryPlayButton`, `libraryRowMenu`.

Top 10 longest functions / view bodies across `macos/` after this change:

| # | Lines | Location | Declaration |
|---|---|---|---|
| 1 | 176 | `SidebarView.swift:17` | `var body` |
| 2 | 147 | `SyncView.swift:20` | `var body` |
| 3 | 139 | `Browse/TourPickerSheet.swift:23` | `var body` |
| 4 | 132 | `CouchTourApp.swift:26` | `var body` (Scene) |
| 5 | 132 | `CastRoutePicker.swift:40` | `var body` |
| 6 | 126 | `LocalPlaylistView.swift:33` | `var body` |
| 7 | 106 | `PlayerRailView.swift:125` | `showMetadata(_:)` |
| 8 | 105 | `ExpandedNowPlayingView.swift:257` | `trackTitleBlock` |
| 9 | 101 | `CouchTourKit/Artwork.swift:68` | `curatedPalette` (data table) |
| 10 | 95 | `UITestHarnessView.swift:187` | `runChecks()` |

Items 1-8 are outside #860's file list. Follow-up: #864.

## Changes since #489

- `ExpandedNowPlayingView.body` (428) and `PlayerRailView.body` (397), the top two in the last report, have since been split and no longer appear in the top 10.
- `SearchView.body` (240, #3 last time) and `LocalPlaylistsView.tableRow` were split in this pass.
- New files since #489 (`UITestHarnessView`, `PublicPlaylistsView`, `LibrarySources`, `PublicPlaylists`, `Discover`, `Diagnostics`/`DiagnosticsLog`) were audited: no leaks or dead declarations found.
- `Player.swift` gained a `deinit` cleanup for the failure observer and leveling task.
