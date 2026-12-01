# Codebase health: Android client (#859, part of #856)

Scope: `app/src/main/java/dev/mike/couchtour/` (the `:app` module). Audited files:
`MainActivity`, `ShowScreens`, `CatalogScreens`, `HomeScreen`, `LibraryScreens`,
`AccountScreens`, `PlaybackService`, `PlayerViewModel`, `Sync`, `Artwork`. macOS and
sync/scripts are sibling sub-issues. Previous pass: #488. Next pass: diff against this file.

## Changes since #488

- `MainActivity.kt` (4835 lines then, 1224 now) was split into `ShowScreens.kt`,
  `CatalogScreens.kt`, `HomeScreen.kt`, `LibraryScreens.kt` and `AccountScreens.kt` (the
  follow-up #495 landed). `Sync.kt` grew from ~640 to ~840 lines.
- Every #488 finding re-checked: the `lifecycleScope` fix (`MainActivity.kt:133`), the
  `PlayerViewModel` dead-branch removal and the `PlayerViewModel.refresh()` /
  `PlaybackService.onCreate()` splits are all still in place.
- #494 (deprecated-API / KTX modernization) remains out of scope.

## Leaks

Method: grepped `app/src/main` for `Cursor`, `openInputStream`/`openOutputStream`,
`FileInputStream`/`FileOutputStream`, `.execute()`, `MediaMetadataRetriever`,
`ParcelFileDescriptor`, `openFileInput`, `CoroutineScope(`, `addListener`, `registerReceiver`.

| Where | Finding | Action |
|---|---|---|
| `Api.kt:207`, `Relisten.kt:415`, `YouTube.kt:117`, `YouTubeStreams.kt:99`, `VolumeLeveling.kt:279,288`, `Sync.kt:235` | OkHttp `.execute()` | Left: every call is wrapped in `.use {}`. |
| `DiagnosticsLog.kt:190,204` | `FileOutputStream` | Left: opened with `.use {}`. |
| `Qr.kt:112` | CameraX `addListener` / `ImageAnalysis` | Left: `ImageProxy` is closed on every path. |
| `PlayerViewModel.kt:140,150` | `MediaController` future listener and `Player.Listener` | Left: `onCleared()` calls `controller?.release()`, which drops the listeners. The future listener is guarded with `runCatching`. |
| `PlaybackService.kt:128,264,445` | service `scope`, `playerListener` on local and cast players | Left: `onDestroy()` cancels `scope` and releases both players. |
| `MainActivity.kt:133` | launch-time catch-up sync | Left: `lifecycleScope.launch` (the #488 fix still holds). |
| `Sync.kt:702` | `debounceScope = CoroutineScope(Dispatchers.IO)` | Left: process-global debounce by design; the single `pushJob` is cancelled and replaced on each request. |
| `CrashCapture.kt:52`, `CouchTourApp.kt:35`, `FeedbackButton.kt:145` | `CoroutineScope(Dispatchers.IO)` default parameters | Left: one-shot work, no retained scope. These files are outside this pass's edit list. |
| all of `app/src/main` | `Cursor`, `MediaMetadataRetriever`, `ParcelFileDescriptor`, `openInputStream`, `registerReceiver` | None present. |

No leaks found; nothing needed fixing this pass.

## Dead code

Method: for every top-level and private function, composable, class, object and property in
the ten audited files, counted whole-word occurrences across `app/src`; anything with a
single occurrence (its declaration) was a candidate.

| Where | Finding | Action |
|---|---|---|
| `Sync.kt:166` | `val targetHost = target.host`, never read | **Removed.** `grep -rn targetHost app/src` returns 0 matches. |

All #488 removals (`SurpriseMeButton`, `AnniversaryCard`, `ResumeCard`, `ArtworkBox`,
`AudioQualityBadge`, `ProgressBarOverlay`, `LedgerToggle`, etc.) are still absent.

## Complexity

Method: ranked every function in the audited files by line span (declaration to closing
brace). Splits are extract-function only: no logic or UI change, and the *why* comments
moved with their code.

### Splits performed

| Function (was) | File | Extracted helpers | Result |
|---|---|---|---|
| `HomeScreen` (512 lines) | `HomeScreen.kt:68` | `HomeDateHeader`, `InProgressSection`, `NextTourStopCard`, `DiscoverSection` (private composables; state stays in `HomeScreen`, passed as params/callbacks) | 512 → 256 |
| `SyncScreen` (236 lines) | `AccountScreens.kt:202` | `PairingCodeCard`, `DeviceListSection` | 236 → 178 |

### Top 10 longest functions (after this pass)

| # | Function | File | Lines |
|---|---|---|---|
| 1 | `HomeScreen` | `HomeScreen.kt:68` | 256 |
| 2 | `drawProceduralCassette` | `Artwork.kt:570` | 242 |
| 3 | `SearchResultsList` | `MainActivity.kt:479` | 234 |
| 4 | `ShowHeader` | `ShowScreens.kt:711` | 230 |
| 5 | `RecordingHeader` | `ShowScreens.kt:245` | 213 |
| 6 | `NextTourStopCard` | `HomeScreen.kt:400` | 183 |
| 7 | `SyncScreen` | `AccountScreens.kt:202` | 178 |
| 8 | `App` | `MainActivity.kt:163` | 162 |
| 9 | `LocalPlaylistScreen` | `LibraryScreens.kt:247` | 134 |
| 10 | `InProgressLedgerRow` | `HomeScreen.kt:667` | 130 |

Left: `drawProceduralCassette` is a linear Canvas drawing routine; `SearchResultsList`,
`ShowHeader` and `RecordingHeader` are the next candidates for a later pass.
`NextTourStopCard` was extracted whole and is itself a candidate for a further split.

## Follow-up issues

- #494 — Deprecated-API / KTX modernization (out of scope here).

## Verification

`JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home" ./gradlew testDebugUnitTest`
passes after the changes. The split screens (Home, Sync) are Compose-only restructures with
no UI test coverage of their own; give them a quick look on the next beta.
