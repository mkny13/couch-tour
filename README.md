# Couch Tour

An unofficial native client across Android phone, Google TV, and macOS, plus a sync
backend, for [phish.in](https://phish.in), the open-source live Phish archive, and
[Relisten](https://relisten.net), the open-source live-music archive covering roughly 200
more bands. Built for two things above all: real native media controls, and never losing
your place.

Not affiliated with phish.in, Relisten, Phish, or any of the artists whose shows they
archive. Audio for Phish streams from phish.in's public API, used with the maintainer's
permission; audio for other artists streams from Relisten's public API, which serves files
hosted on archive.org.

## What works (MVP)

- Browse artist → year/era → shows → tracks, grouped by set
- Search songs, venues, and dates; tap a hit to play it inside its show
- Tap any track to queue the whole show from that point
- Playback stops at the end of the show rather than rolling into the next one
- Lockscreen, notification, Bluetooth, and headset-button controls
- Playback continues when the app is backgrounded or the screen is off
- Position is remembered per show and restored from a "Continue listening" row on the home
  screen — for every show you've opened, not just the last one
- Shows played through to the encore are marked finished and drop out of "Continue
  listening"; opening one again restarts it from the top
- A History screen lists everything you've played — in progress, completed, or removed by
  hand — with the completed ones marked
- A Library screen lists your saved items across both backends — saved shows, local playlists, and Relisten liked tracks, plus live phish.in playlists, shows, and tracks when signed in (macOS too: fetched live, never mirrored, nothing requested when signed out)
- On a "Continue listening" card: tap to open it, tap the play button to resume, long-press
  for open / mark completed / remove
- "Shuffle all" on My tracks plays your liked tracks in random order
- Like shows, tracks, and playlists, with like counts shown throughout
- Tap the mini-player, or the media notification, to open the full-screen Now Playing
  view, with a background tinted from the current artwork
- Log in to your phish.in account to see your liked shows, liked tracks, and playlists
  (both created by you and liked)
- Browse and search public playlists; playlist excerpts are clipped correctly
- "Continue listening" shows whichever you played — a show from a show page, a playlist
  from a playlist page
- Cast to a Chromecast or a Google TV: the cast button appears once a device is on the
  network, playback moves to it mid-track, and the same controls, progress saving, and
  scrobbling carry on
- Google TV surface: remote-driven browse and playback from the TV home screen, with the same
  playback controls and resume as the phone
- Android Auto: browse Years → shows → tracks and Continue Listening from the car head
  unit, with the same playback controls as the phone
- Cross-device progress sync: pair devices with a QR code so your resume positions and
  listening history follow you between phone and Mac
- Home is an artist list — Phish first, then Grateful Dead, Widespread Panic, and the rest
  of Relisten's ~200, most-recorded first — with the same resume, history, and Android Auto
  support across all of them. Shows with more than one taped recording get a tape switcher,
  and each tape keeps its own resume point. Likes, playlists, and login stay phish.in-only
- Search spans every artist, not just Phish: shows, songs, and venues across phish.in and
  Relisten fan out together, with a filter chip row when a query hits more than one band
- Artist pages with a matched YouTube channel get a video section; tapping a video plays it
  through the same session as everything else, defaulting to audio-only background playback
  with a toggle to switch to video
- Where a show matches an officially released live album on Spotify or Tidal, a link on the
  show page opens it in that app — playback stays in Couch Tour, this is just a pointer to
  the official release
- Volume leveling across sources: background decode-ahead measurement (EBU R128 / BS.1770)
  applies a static gain per recording so audience tapes and hot soundboard mixes play back at
  consistent loudness across both Android and macOS (opt-in toggle in Settings)

## Not in yet

Offline downloads and crossfade are **not planned** — deliberately out of scope, not pending.
See [ROADMAP.md](ROADMAP.md) for the full list and open questions, and [DECISIONS.md](DECISIONS.md)
for why the app looks the way it does today.

## Casting

The cast button sits in the top right of every screen, and only appears when there is a
device to cast to. Tap it, pick a device, and playback moves there from wherever it had
got to; the mini player then reads "Casting to <device>". Stop casting from the same
button, which loads the queue back onto the phone at the same position, paused.

Nothing to configure: it uses Google's stock media receiver, so no receiver app is
registered and no API key is involved. A phone without Google Play services simply never
shows the button.

The phone's volume keys control the TV while casting, and the volume slider follows changes
made at the other end.

Two things to know:

- Playlist **excerpts play in full** on a Chromecast. A receiver plays whole files, so the
  clipping that makes an excerpt an excerpt is a local-player feature only.
- Stopping the cast session leaves the queue **paused** on the phone rather than resuming
  out loud — the session usually ends because someone else wanted the TV.

## Build

Requires JDK 17 and the Android SDK. `local.properties` points at the SDK and is
machine-specific — don't commit it.

### Last.fm

The official Last.fm app scrobbles from any app that publishes a MediaSession, which this
one does. Open the Last.fm app → Account → "Scrobble from…" and switch on Phish.in. It
appears there once this app has played something. No API key, no rebuild.

The app publishes the track title as the title, the artist — "Phish", or the show's own
artist for a Relisten recording — as the artist, and the show it was played at as the
album — including for playlist tracks, which are attributed to their own show rather than
to the playlist.

Debug APK:

```bash
./gradlew assembleDebug
```

Output lands at `app/build/outputs/apk/debug/app-debug.apk`. Google TV builds from the same
`:app` module and the same `assembleDebug` output — there is no separate TV module or
variant (D233).

### macOS

- **CouchTourKit package:** `cd macos/Packages/CouchTourKit && swift test`. If it fails with `__allocating_init`, Xcode itself (not just Command Line Tools) is required (D115).
- **App target:** Regenerate project with `cd macos && xcodegen generate`, then build:
  ```bash
  xcodebuild -project CouchTour.xcodeproj -scheme CouchTour -configuration Debug -destination 'platform=macOS' build
  ```
- **Install & Relaunch:** `macos/scripts/install.sh` (builds, ad-hoc signs, installs to `/Applications`, relaunches).

### Sync backend

`sync/` is a Cloudflare Worker + D1 service (`https://couch-tour-sync.mkastellec.workers.dev`).
- **Local dev:** `cd sync && npm install && npm run db:migrate:local && npm run dev` (runs local D1 at `http://localhost:8787`).
- **Typecheck:** `cd sync && npm run typecheck`.
- **Deployments:** Never deploy by hand. `.github/workflows/sync-deploy.yml` deploys to staging, runs smoke tests, applies migrations, and promotes to prod on push to `main` for `sync/**`. Dispatch on demand with `gh workflow run sync-deploy.yml`.

#### Environments, overrides, and smoke reset

- **Defaults**:
  - Production builds (Android `release`, macOS `CouchTour`) point to `https://couch-tour-sync.mkastellec.workers.dev`.
  - Debug & beta builds (Android `debug`/`-PsideInstall=true`, macOS `CouchTourBeta`) point to `https://couch-tour-sync-staging.mkastellec.workers.dev`.
- **Host Overrides**: Switching the sync host automatically clears the local token store so the client starts unpaired against the new host.
  - **macOS** (`--sync-base-url=<url>` or `COUCHTOUR_SYNC_BASE_URL` env var):
    ```bash
    # Point Mac beta back at production
    /Applications/Couch\ Tour\ Beta.app/Contents/MacOS/Couch\ Tour\ Beta --sync-base-url=https://couch-tour-sync.mkastellec.workers.dev

    # Point Mac production app at staging
    /Applications/Couch\ Tour.app/Contents/MacOS/Couch\ Tour --sync-base-url=https://couch-tour-sync-staging.mkastellec.workers.dev
    ```
   - **Android** (`syncBaseUrl` intent extra, debug/beta builds only — see D323):
     ```bash
     # Point Android beta back at production
     adb shell am start -n dev.mike.couchtour.beta/dev.mike.couchtour.MainActivity --es syncBaseUrl https://couch-tour-sync.mkastellec.workers.dev

     # Point regular debug build at production
     adb shell am start -n dev.mike.couchtour/dev.mike.couchtour.MainActivity --es syncBaseUrl https://couch-tour-sync.mkastellec.workers.dev

     # Point beta back to staging
     adb shell am start -n dev.mike.couchtour.beta/dev.mike.couchtour.MainActivity --es syncBaseUrl https://couch-tour-sync-staging.mkastellec.workers.dev
     ```
     Release builds ignore `syncBaseUrl` entirely so an installed app cannot redirect sync traffic.
- **Staging Reset**: `scripts/smoke-sync-reset.sh` empties staging tables (`progress`, `favorite_artists`, `favorite_shows`, `liked_tracks`, `external_sources`, `seqs`, `pairings`, `devices`, `groups`) via `wrangler d1 execute couch-tour-sync-staging --remote`. Hard-guarded against running on prod.
  ```bash
  # Dry run (prints command)
  scripts/smoke-sync-reset.sh

  # Execute reset
  scripts/smoke-sync-reset.sh --yes
  ```

## Tests

1152 Android unit tests (including Robolectric Compose UI suites), no device or emulator required:

```bash
JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home" ./gradlew testDebugUnitTest
```

Or just `./gradlew testDebugUnitTest` if `JAVA_HOME` is already set. Full HTML report lands in
`app/build/reports/tests/testDebugUnitTest/index.html`.

809 macOS package tests under `macos/Packages/CouchTourKit`:

```bash
cd macos/Packages/CouchTourKit && swift test
```

And the macOS app-target unit tests (`CouchTourTests`, 13 tests) and deterministic XCUITest suite (`CouchTourUITests`, 28 tests):

```bash
cd macos && xcodegen generate && xcodebuild -project CouchTour.xcodeproj -scheme CouchTour -destination 'platform=macOS' test -only-testing:CouchTourTests -only-testing:CouchTourUITests
```

92 sync backend tests, run against real Miniflare D1 rather than a mock:

```bash
cd sync && npm test
```

The `checks` workflow (`.github/workflows/checks.yml`) runs `scripts/checks/check-mockup-data.sh` on every PR; it fails when mockup/placeholder data (lorem ipsum, hardcoded artist names) shows up in shipping code outside previews. Exceptions go in `scripts/checks/mockup-allowlist.txt`, each with a reason. Self-test: `scripts/checks/test_check_mockup_data.sh`. It also runs `scripts/checks/test_check_appcast.sh`, verifying `scripts/checks/check_appcast.py` which guards against duplicate versions in Sparkle appcast feeds (`appcast.xml`/`appcast-beta.xml`) and powers the daily feed repair workflow (`.github/workflows/appcast-check.yml`, D354).

The `test` job also runs `scripts/test_publish_appcast.sh` (headless, local bare repo): it checks the Sparkle appcast publish to the `appcast` branch (D340).

Install to a connected device or running emulator:

```bash
./gradlew installDebug
```

## Layout

| File | Role |
|---|---|
| `Api.kt` | phish.in v2 client — OkHttp + kotlinx.serialization |
| `Relisten.kt` | Relisten client, DTOs, and mapping into the backend-neutral model |
| `Catalog.kt` | Backend-neutral browse/play model (`ArtistRef`, `ShowDetail`, …) and the `MusicSource` seam both backends and both UIs (phone, Auto) share |
| `Auth.kt` | Encrypted token storage and the signed-in session (phish.in only) |
| `PlaybackService.kt` | `MediaSessionService` owning both players; also writes progress and serves the Android Auto browse tree |
| `Browse.kt` | Android Auto's browse-tree media IDs (`BrowseNode`) |
| `PlayerViewModel.kt` | `MediaController` connection and UI-facing player state |
| `MediaItems.kt` | Builds the queue items — metadata, extras, clipping, MIME type |
| `Cast.kt` | Cast options, the session state, and the queue-item converter |
| `CastButton.kt` | Cast button and device picker, driving `MediaRouter` directly |
| `Progress.kt` | Declares PhishInDb and the progress and source_loudness tables |
| `DiagnosticsLog.kt` | On-device rotating diagnostics log (retention, redaction, tail, summary) |
| `Loudness.kt` | ITU-R BS.1770 integrated loudness meter and gain calculation |
| `SourceLoudness.kt` | source_loudness cache and Room DAO |
| `Sync.kt` | Cloudflare Worker sync client, mutation tracking, and background worker |
| `Qr.kt` | QR code generation and camera scanning for cross-device sync pairing |
| `YouTube.kt` | YouTube Data API v3 client and video metadata DTOs |
| `YouTubeCatalog.kt` | Curated artist-to-channel mapping and catalog source |
| `YouTubeStreams.kt` | Stream extraction and playback URL resolver for YouTube media |
| `Waveform.kt` | Waveform peak & envelope extraction and caching from phish.in and archive.org |
| `DesignComponents.kt` | Ledger design tokens and reusable components (hairlines, badges, waveform scrubber, play buttons) |
| `NowPlaying.kt` | Full-screen Now Playing sheet with ambient artwork glow, tape specs, waveform scrubber, and transport controls |
| `Format.kt` | Formatting helpers for durations, progress fractions, timestamps, and show dates |
| `LibrarySources.kt` | Pure domain models, adapters, filtering, and sorting for Library and History |
| `LibraryScreen.kt` | Library tab UI — search, type filter chips, sorting, and honest empty states |
| `MainActivity.kt` | Compose UI — home, search, shows, artists, recordings, mini player |
| `TvMainActivity.kt` | Google TV entry Activity (Leanback launcher) |
| `TvBrowse.kt` | Google TV browse UI across artists, years, shows, and tracks |
| `TvNowPlaying.kt` | Google TV Now Playing screen and remote transport controls |

For the macOS client, see `macos/Packages/CouchTourKit` for the shared Swift package and `macos/CouchTour` for the SwiftUI app. For the sync backend, see `sync`.

## API notes

### phish.in

Base URL `https://phish.in/api/v2`. No key needed for browsing.

Two things that will bite you if you extend this:

- `/years` returns **periods**, not years. Most are a single year (`"1997"`), but early ones
  are ranges (`"1983-1987"`). Ranges must go to `year_range=`; sending one to `year=`
  returns an empty list rather than an error.
- Most shows in the archive have **no audio**. Always filter with
  `audio_status=complete_or_partial`, and drop individual tracks whose `mp3_url` is null —
  `partial` shows have gaps.

### Relisten

Base URL `https://api.relisten.net/api`. No key, no documented rate limit. Artists and
years are `/v3`; the per-show endpoint with every recording is still `/v2`.

- Track `duration` is **seconds**, not milliseconds like everywhere else in this app.
- `sources` (recordings) arrive **pre-sorted by rating**, so the default tape is just the
  first one. Don't tie-break on `is_soundboard` — a soundboard can rank below the top slot.
- `mp3_url` is nullable; drop tracks without one, the same rule phish.in's `Track` follows.
- An artist's `features.sets` and `features.multiple_sources` flags are real and worth
  reading rather than assuming — they differ artist to artist (false and true, respectively,
  for Grateful Dead; the reverse for Phish).
- `/v3/search?q=` takes the term as a **query parameter**, not a path segment like phish.in's
  `/search/{term}`. It returns six buckets, each capped at 20 hits; this app uses Artists,
  Shows, Songs, and Venues, and drops Sources (free-text taper-note matches) and Tours (no
  screen to land on). Songs and venues aren't playable themselves — they resolve to a show
  list through `song:`/`venue:`-namespaced `PeriodRef` ids that route to
  `/v3/artists/{slug}/songs/{uuid}` and `.../venues/{uuid}`.
