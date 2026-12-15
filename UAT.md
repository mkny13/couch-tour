# UAT — manual verification owed

Things that can only be confirmed by a human using the app. Automated suites cover Android
Robolectric/Compose flows, macOS XCUITest, and smoke user journeys, but real-device and
real-network behaviors below benefit from human verification.

UAT is post-ship review, not a pre-ship gate (issue #251). Findings marked `[!]` become follow-up
bug issues rather than blocking releases that already shipped.

**Check items off in the local board** rather than editing this file by hand:

```bash
python3 scripts/uat-server.py
```

It serves `http://127.0.0.1:4785`, writes straight back to this file, and needs no dependencies.
Committing the result is what makes the outcome visible to Claude and to Kanban tasks.

**Status meanings**

| Mark | Means |
|---|---|
| `- [ ]` | Not yet tested |
| `- [x]` | Works — considered done |
| `- [!]` | **Needs work** — a real bug report. The note underneath is the symptom; whoever picks the feature up next reads it before starting. |

Add new items when finishing a batch. Keep the `uat-NNN` ids stable and never reuse one.

Marking an item `[!]` with a note also files a `type:bug p1` GitHub issue automatically
(`scripts/uat-server.py`, D241): the first `[!]` opens the issue, a re-mark comments on
the still-open issue instead of duplicating it, and the issue number is remembered on the
note line as `(→ #N)`. Passing or clearing never closes the filed issue — that stays a
human/Mahler decision through the normal pipeline.

---

## Batch 1 — macOS tag filter, sort, artwork, context menu (v0.63, #67/#21/#62/#115, D206)

Zero click-through happened for this batch — the machine's display session was locked for its
whole run, so nothing below has ever been exercised by anyone.

- [ ] `uat-001` **Show sort control** (macOS) — Artist → a year → shows. Change the toolbar sort to "Top Rated", then "Trending (48h)". List reorders each time, with no spinner and no refetch.
- [ ] `uat-002` **Sort survives nothing it shouldn't** (macOS) — With a non-default sort applied, navigate into a show and back. Confirm what happens to the sort is sane (either preserved or reset — just not a crash or an empty list).
- [!] `uat-003` **Tag filter on a show list** (macOS) — Same screen. The tag picker appears only when the shows actually carry tags; picking one narrows the list; picking "All" restores it.
  > give me some examples to try. clicking the one I found, "partial" in the phish list has no different effect than clicking anywhere else on that item
- [x] `uat-004` **Tag filter on search** (macOS) — Search something broad ("dark star"). Tag picker narrows results. Then change the query so the selected tag no longer exists in the results — it must fall back to "All", not show an empty list.
- [!] `uat-005` **Procedural artwork** (macOS) — Find a Relisten (non-Phish) show, which has no artwork. Home cards and the player show a coloured gradient with the artist's monogram, not a grey music-note box. The same show always gets the same colours.
  > not really a bug but note in all situations, it's always properly displayed as "moe." with lowercase and period. This is th eonly band with this rule
- [ ] `uat-006` **Artwork date badge** (macOS) — On the large artwork (Now Playing inspector), a date badge appears; on the small mini-player thumbnail it does not.
  > shows but date format must always be YYYY-MM-DD
  > D231 (#62): the badge was still a stylized `"1977 · 05/08"` (macOS) / `"1977 · MAY 08"`
  > (Android) despite earlier notes claiming this was fixed. Now renders literal `YYYY-MM-DD`
  > on both platforms — needs a fresh look to confirm.
- [x] `uat-007` **Continue Listening context menu — Home** (macOS) — Right-click a Continue Listening card on Home. Open / Mark Completed / Remove all appear and all three do what they say.
- [x] `uat-008` **Continue Listening context menu — Listening screen** (macOS) — Same three actions on a row in the full Listening screen, behaving identically to the Home shelf.

## Batch 2A — Android list sort and filter (v0.62, #91/#116/#90, D205)

Unit-tested (473 passing) but never run on a device.

- [x] `uat-009` **Artists sort toggle** (Android) — Artists screen. Toggle Popular ↔ A–Z; order changes. Favorites stay in their own pinned section under both, and Phish stays pinned above both.
- [x] `uat-010` **Artists filter field** (Android) — Type a partial band name. List narrows, including matching a favorited artist. Clearing restores the full list; a no-match query shows a sensible empty state, not a blank screen.
- [x] `uat-011` **Search result sort** (Android) — Search, then switch sort between Relevance / Newest / Oldest / Most liked. Under "Most liked", Relisten hits (which have no like count) settle at the end rather than scattering.
- [x] `uat-012` **In-playlist search — phish.in playlist** (Android) — Open a public playlist, use the new search field, confirm it filters that playlist's tracks.
- [!] `uat-013` **In-playlist search — local playlist, and reorder interlock** (Android) — Open a local mixtape, filter it, and confirm drag-to-reorder is disabled while a filter is active. **This is the one worth testing hardest** — reordering a filtered list would silently scramble the real track order.
  > drag to reorder doesn't work,period

## Batch 2B — macOS list sort and filter (#91/#116/#90, D210)

macOS parity for Batch 2A. Unit-tested (400 passing) but, like Batch 1, never clicked — the same
locked display session blocked it, and `osascript` additionally lacked Accessibility permission.

- [ ] `uat-021` **Artists sort toggle** (macOS) — Artists screen. Toggle Popular ↔ A–Z. Order changes, Favorites stay in their own section, and an artist appears in Favorites *or* the main list but not confusingly duplicated.
- [ ] `uat-022` **Artists filter field** (macOS) — Type a partial band name; list narrows, including favorited artists. Clearing restores everything; a no-match query shows a sensible empty state.
- [ ] `uat-023` **Search result sort** (macOS) — Switch between Relevance / Newest / Oldest / Most liked. Under "Most liked", Relisten hits (no like count) settle after phish.in hits rather than scattering.
- [ ] `uat-024` **Local playlist search + reorder interlock** (macOS) — Filter a local playlist and confirm drag-to-reorder is disabled while the filter is active. Same scrambling hazard as `uat-013` on Android — worth testing hard.
- [ ] `uat-025` **Android/macOS agreement** (both) — Sort the same artist list both ways on phone and Mac. Same ordering under the same option; this is a parity batch, so a divergence is the bug.

## Batch 4 — catalog cache (#61, D207)

Behaviour change with no UI, so the only real check is that nothing went stale or stuck.

- [x] `uat-014` **Back-navigation is faster** (Android) — Artist → year → shows → back → into the same year again. The second entry should be visibly quicker and not re-show a loading spinner.
- [x] `uat-015` **Back-navigation is faster** (macOS) — Same walk on the desktop app.
- [ ] `uat-016` **No cross-artist bleed** (either platform) — Open artist A's 1995, go back, open artist B's 1995. B must show B's shows. A cache keyed carelessly would show A's.
- [ ] `uat-017` **Fresh data still arrives** (either platform) — Leave the app open a while, then revisit a previously-viewed list. Nothing should be permanently frozen to a stale copy.

## Pre-existing, carried from ROADMAP's device checklist

Long-standing items that predate this sprint.

- [ ] `uat-018` **Notification audio ducking** (Android, #23/D93) — Play a show, trigger a system notification sound, confirm audio ducks smoothly and recovers.
- [!] `uat-019` **Native share sheet** (Android, #19/D155–D156) — Share a show and a track; confirm the chooser opens and the shared URL resolves in another app.
  > phish.in links are good. relisten ones don't appear to have correctly formatted URLs. They return a relisten page but not the actual show page
- [x] `uat-020` **Reactive background sync** (macOS, D172) — Play something on the phone and confirm the Mac's Continue Listening updates in the background without being touched.

## Sleep / rate change sync resilience (#127, D211)

- [ ] `uat-026` **Mac sleep/wake does not clobber newer remote progress** (both) — Listen to a track on Android to advance it past what was paused on macOS. Let the Mac sleep or change audio outputs. Wake Mac or launch Couch Tour; verify Android's newer track remains current and is not reverted by the Mac.

## Batch 5 — Ledger Design Revamp (Android & macOS)

- [ ] `uat-027` **Ledger Theme & Navigation** (Android) — Bottom nav bar with 4 tabs (Home, Search, Library, Settings), docked mini-player with 2px spec gradient progress bar. Dark and light appearance toggle.
- [ ] `uat-028` **Now Playing Waveform & Controls** (Android) — Waveform scrubber responds to scrubbing/seeking. Dark hero artwork gradient fade vs clean plain white background on light theme. Transport row order: add-to-playlist, previous, play/pause, next, like/heart.
- [ ] `uat-029` **Library Screen with Type Badges** (Android) — 4 filter chips (All, Playlists, Shows, Tracks), sort dropdown, and fixed-width 44dp type badges (LIST, SHOW, TRACK) with aligned text rows.
- [ ] `uat-030` **3-Pane Desktop Layout** (macOS) — Left sidebar (~236px) with navigation, favorites, and sync status; center content; right player rail (392px) with waveform scrubber and up-next queue.
- [ ] `uat-031` **Expanded Now Playing View** (macOS) — Full window expanded player modal with 440px artwork tile, ambient blurred background wash, waveform scrubber, and collapse affordance.
- [ ] `uat-032` **Show Detail Multi-Column & Conic Glow** (macOS) — Breadcrumbs, 160×160 artwork with conic glow blur, stats row, action pills (Resume, Like, Add to playlist), 2-column setlist layout with compact durations and hairlines, active track highlight bar.
- [ ] `uat-033` **Desktop Library Table** (macOS) — Category filter tabs (All, Playlists, Shows, Tracks), sort chips ("Recently added", "Artist"), fixed-column table (`TYPE`, `NAME`, `ARTIST`, `RATING`, `LENGTH`, `ADDED`, play, dots menu), and "New playlist +" creation sheet.
- [ ] `uat-034` **macOS Light Mode Player Contrast & Search Filters** (macOS) — Expanded Now Playing and Player Rail have dark, high-contrast text (`#20222C`) in Light mode; search filter pills (Sort, Artist, Soundboard, Jam chart) dynamically filter and sort search results.
- [ ] `uat-035` **Show Detail Action Pills & Next Tour Stop Tap** (Android) — ShowHeader and RecordingHeader action pills (Resume, Saved, Add) respond to touch; tapping Next Tour Stop card navigates to show details.
- [ ] `uat-036` **Saved Shows & Library Bookmark Parity** (Android) — On Android Show/Recording header, pills dynamically toggle between Play/Resume and Save/Saved; saved shows display bookmark icons on Home "On This Date" cards and populate Library → Shows with formatted YYYY-MM-DD dates (D303). (macOS no longer has a Save/bookmark concept — removed in #148/D229 and replaced by Like + Add to Playlist; its verification is `uat-050`.)
- [ ] `uat-037` **Now Playing Tape Lineage & Show Rating** (Android) — Now Playing screen tape header displays dynamic tape lineage (SBD / AUD / taper details) and renders "SHOW RATING ★ 4.6" when a rating is present.
- [ ] `uat-038` **Now Playing Set & Track Eyebrow & FLAC Pill Condition** (Android & macOS) — Verify Now Playing screen eyebrow displays `SET <I/II/ENCORE> · TRACK <N>` (e.g. `SET II · TRACK 4`) rather than just `TRACK <N>`. Confirm the FLAC pill only appears when playing FLAC audio. On macOS Expanded Now Playing, verify the 3rd column displays `SET` / `II · Track 4`.
- [ ] `uat-039` **Waveform Scrubber Needle & Height Scaling** (Android & macOS) — Verify Android waveform scrubber displays a 2px rounded needle cursor at the playhead position. Verify macOS waveform scrubber renders at full 64px height in the Right Player Rail and 110px height in Expanded Now Playing. Confirm Relisten tape set headers show set durations and gradient hairlines.
- [ ] `uat-040` **Light Mode Secondary Text Readability & Sidebar Settings** (macOS) — Switch macOS system appearance to Light Mode. Verify secondary/subtle text (dates, venue names, durations, search results, track lists, breadcrumbs) has sharp contrast and readability (`#3F424D` / `#5A5E70`) on light backgrounds. Click the Settings gear button in the sidebar footer and verify the Settings window opens directly.
- [ ] `uat-041` **Dynamic Waveform Visualization** (Android & macOS) — Play a phish.in track (e.g. Bathtub Gin or Tweezer) and a Relisten track (e.g. Grateful Dead or Billy Strings). Verify the waveform scrubber displays unique, dynamic peak heights reflecting the actual track dynamics rather than the static repeating diamond wave pattern.
- [ ] `uat-042` **Smooth Continuous Silhouette Waveform Visualization** (Android & macOS) — Play any track on phish.in or Relisten (e.g. Grateful Dead). Verify the waveform scrubber renders as a continuous, organic silhouette matching the phish.in and relisten.net web players (Option 1), with smooth top/bottom contours, unplayed opacity, spec-gradient played audio fill, continuous center hairline, and 2px playhead needle cursor.
- [ ] `uat-076` **Now Playing scrubber zero progress on unknown duration** (Android) — Open Now Playing during initial track buffer/load when duration is unknown (e.g. first launch of a track, buffering state). Verify waveform shows no played gradient and no needle flash at 41%, and progress stays at 0% until duration resolves. Seeking should be disabled until duration is known.
- [ ] `uat-084` **Transport Previous/Next button VoiceOver labels** (macOS) — Launch Couch Tour on macOS with VoiceOver enabled (⌘F5). Focus Previous and Next buttons in the Player Rail and in Expanded Now Playing; verify VoiceOver announces "Previous track, button" and "Next track, button" rather than the SF Symbol name ("backward.fill" / "forward.fill").


## Feedback Restoration, In-Progress Item Context Menu & Year-Based Tour Selection

- [ ] `uat-043` **Feedback button on every screen** (Android) — Verify Feedback icon button is present in the headers of Home, Library, Settings, drilled-down views (via Header), and Now Playing, and tapping it launches GitHub issues with pre-populated screen route and device metadata.
- [ ] `uat-044` **Long-press on In-Progress items** (Android) — Long press on an item in the Home "IN PROGRESS" section or History to bring up the context menu (Resume playback, Open show/playlist, Mark completed, Remove from In Progress, Delete from history), and confirm each action works as expected. (Library rows have their own dedicated Open show / Remove from Library context menu per D303.)
- [ ] `uat-045` **Year-based Tour Selection in Next Stop** (Android) — Tap an artist chip in Next Stop to edit tracking; select a year to view all historical tours from that year, choose a specific tour (or all shows in that year), and verify Next Stop updates appropriately.


## Home fake shows & unwired elements removed (#144)

- [ ] `uat-046` **Home shelves clean and honest (#144)** (macOS) — Launch Home: In Progress top ledger bar has no unwired "Recently played" / "All artists" pills or static arrow circles; On This Date header has no non-functional arrow circles. Fresh/empty history displays honest empty states ("Nothing in progress", "No shows on this date"), and playing/favoriting populates shelves with real shows and ratings. Horizontal scrolling operates smoothly via trackpad swipe or Shift+Scroll.

## Settings: Audio Quality, Gapless & Account (#141)

- [ ] `uat-047` **Audio quality preference** (Android) — Settings → PLAYBACK shows a real "Audio quality" row reading "FLAC (lossless)" by default; tapping it opens a FLAC/MP3 radio picker. Pick MP3, restart the app: the row still reads "MP3". Play a Relisten tape that has FLAC (e.g. a Grateful Dead soundboard) before and after the switch: the Now Playing quality badge shows FLAC first and MP3 after — the next queue you start plays the MP3 stream.
- [ ] `uat-048` **Gapless playback toggle** (Android) — PLAYBACK has a "Gapless playback" switch, default on. During a segue of back-to-back tracks (e.g. any Relisten tape), the next track starts without a noticeable buffering stall while the toggle is on; the toggle's state persists across app restarts and applies live to the running queue.
- [ ] `uat-049` **Dead rows removed & sign-out** (Android) — Settings has no "Crossfade" row and no "DOWNLOADS & STORAGE" section (nothing advertises a feature that isn't coming). Tapping the account row while signed in opens a "Log out" confirmation; confirming signs out (row returns to "phish.in Account / Sign in") without affecting device pairing or listening history.

## Show Detail: Like + Add to Playlist Replace Save (#148, macOS)

- [ ] `uat-050` **Show header Like & whole-show Add** (macOS) — Show Detail header shows a Like pill carrying the show's like count: tapping it toggles the phish.in show like (requires sign-in; the pill is hidden entirely on Relisten tapes, which have no show-like concept). The "Add to Playlist" pill adds **every track of the show** to the chosen playlist, in set order — not just the first track. No Save/Saved pill anywhere on macOS (Show Detail header, Home On-This-Date cards). Unlabeled tape sources read "Unlabeled source" on the source pill — never a fabricated taper name.

## Local Storage Security Audit (#192)

- [ ] `uat-051` **macOS database excluded from Time Machine** (macOS) — After running Couch Tour at least once (so the database exists), verify the Application Support directory is excluded from backup: `mdls -name com_apple_backup_excludeItem ~/Library/Application\ Support/dev.mike.couchtour/` should show `com_apple_backup_excludeItem = "com.apple.metadata:com_apple_backup_excludeItem"`, or `xattr -l ~/Library/Application\ Support/dev.mike.couchtour/` should include `com.apple.metadata:com_apple_backup_excludeItem`.

## Browse shows by top rated / popular / trending (#21)

- [ ] `uat-052` **Show sort control** (Android) — Open Artist → Year → Shows, cycle through all 7 sort options, confirm list reorders correctly, badges appear, selection persists on back/forward navigation.

## Google TV App Foundation (#182, Part 1 of #9)

- [ ] `uat-053` **TV app appears as a Leanback launcher entry** (Android TV) — On a physical Android TV / Google TV device (or a TV emulator image, not a phone/tablet), install the app and confirm it shows up as its own row entry on the TV home screen (not just in the phone app drawer). Opening it launches `TvMainActivity` — distinct from the phone's `MainActivity` — into the placeholder browse screen, which briefly proves out the shared `Catalog`/`PlaybackService` wiring with an artist count. No playable rows yet; that's Part 2 (#182 is foundation only).


## Source ratings and taper details (#237)

- [ ] `uat-054` **Source picker layout** (Android) — Visual layout of the Source picker on Android — confirm the `★ rating · N reviews`, taper name, and lineage text in each `SourceRow` are not cluttered and render readably, and that the highest-rated source appears at the top of the list (Relisten pre-sorts, no client-side re-sort). Navigate to a multi-source Relisten show (e.g. Grateful Dead 1977-05-08), open the Source picker, and verify.

## Artist page YouTube section (#230, macOS)

- [ ] `uat-055` **Artist page YouTube section** (macOS) — Requires a YouTube Data API key (owner-supplied, D44/D251): `defaults write dev.mike.couchtour.mac youtubeAPIKey <key>` before launching. On the Phish artist page (Artists → Phish), a **YouTube** section renders below the years list, listing the channel's recent videos with thumbnail, title, and publish date. Clicking a video (or its play affordance) opens the Now Playing inspector with the video's thumbnail as artwork (playback itself is #231 — the inspector shows the stub state, no audio yet). Artists with no curated channel (e.g. any Relisten artist) show no YouTube section. With the key unset, the section is hidden entirely. Error path: disconnect network (or exhaust quota) → the section shows "Couldn't load YouTube videos: …" with a working Retry button.

## Help/Feedback button issue submission (#295, macOS)

- [ ] `uat-057` **Help button files a bug report in-app** (macOS, Android) — Click the Help (question-mark bubble) toolbar button (Android: the feedback icon). An in-app form opens with Title and description fields. Fill both and Send: the sheet shows "Filed as issue #N" with a link, and the issue exists on `mkny13/couch-tour` with the `type:bug` label and the bug-report template layout (works from a browser signed in to a work/managed GitHub account, or none, because the browser is never involved). Then turn on airplane mode/disconnect and Send again: the sheet says the report was copied to the clipboard, and pasting shows the title, description and diagnostics. Needs `GITHUB_TOKEN` set on the Worker (#902).

## YouTube API client & stream resolution (#232, Android)

- [ ] `uat-056` **NewPipe stream resolution on device** (Android) — Unit tests cover only a fake resolver; the real `NewPipeStreamResolver` talks to YouTube and can only be verified live. Resolve a real Phish channel video (needs the app wired to a channel + key from Part 2, or a temporary debug harness): `YouTubeStreams.kt`'s resolver returns both a direct audio stream URL and a muxed (video+audio) stream URL, and the true duration in ms. If resolution fails (NewPipeExtractor regularly needs an update after YouTube changes its internals), the failure surfaces as `StreamResolutionException` — record the NewPipeExtractor version that worked.

## Preferred and avoided tapers (#173)

- [ ] `uat-058` **Taper preference cycle in the Source picker** (Android) — Open a multi-source show's Source picker: each row shows a faint thumbs-up icon. Tap it once — row turns preferred (thumbs-up tinted primary, row highlighted, sorts to top, label bold/primary-colored). Tap again — avoided (thumbs-down red, row dimmed, sinks to bottom). Tap a third time — back to neutral (faint icon, default sort). Kill and relaunch the app; preferences persist.
- [ ] `uat-059` **Taper preference cycle in the Source picker** (macOS) — Same cycle on the macOS Show Detail source picker: neutral (grey thumbs-up) → preferred (filled thumbs-up, accent wash, top of list) → avoided (filled thumbs-down red, dimmed, bottom) → neutral. Preferences persist across relaunch, and sorting is stable (within each band the rating order is preserved). Verify a row whose taper is unset ("Unlabeled source") can also be marked — it keys on the row label in that case.

## Volume leveling (#268, macOS)

- [ ] `uat-060` **AUD/SBD leveling end-to-end** (macOS) — In Settings → Playback, turn on "Level volume across sources". Play a quiet audience (AUD) tape of a show, then switch to a loud soundboard (SBD) source of the same show (Source picker): the loudness of the two should be comparable — the hot soundboard should no longer jump out. First play of a source takes a moment (30-second decode-ahead slices measured in the background) — a switch made immediately after the toggle may still play at 0 dB until the measurement lands mid-track (gain applies in place, without a seek or stall). Check the console/app logs for the measurer's request pattern if in doubt. Repeat the comparison after both sources are cached (relaunch): the gain applies immediately at queue start.
- [ ] `uat-061` **Leveling toggle off / Cast exclusion** (macOS) — Toggle "Level volume across sources" off while a leveled source is playing: loudness returns to the raw recording (0 dB) immediately, no stall. Toggle back on: the previously measured gain reapplies quickly (cache hit), without re-measuring network traffic. Start a Google Cast session with leveling enabled: the Cast receiver plays the raw stream (the receiver decodes; no tap gain) — cast volume is controlled solely by the cast volume bar, and disconnecting returns local playback with leveling intact.

## Artist page YouTube section (#233, Android)

- [ ] `uat-062` **Artist page YouTube section** (Android) — Requires a YouTube Data API key (owner-supplied, D44/D251): build with the key configured, then open the Phish artist page (Artists → Phish). A **YOUTUBE** section renders below the years list, listing the channel's recent videos with a 16:9 thumbnail, title, and relative upload date. Tapping a video opens the stub video screen (route `youtube/{videoId}`; playback itself is #234 — the stub says so, no audio yet). Back returns to the artist page with scroll position intact. Artists with no curated channel (e.g. any Relisten artist) show no YouTube section; with the key unset, the section is hidden entirely on all artists. Error path: disable network (or exhaust quota) → the section shows an inline "Couldn't load: …" error rather than silently disappearing.

## Google TV artist & year browse (#225)

- [ ] `uat-063` **TV artist/year browse D-pad navigation** (Google TV / Android TV emulator or physical device) — Launch Couch Tour from the TV launcher (leanback entry point from #182). The artist screen shows rows grouped Phish / Favorites / All artists (mirroring Android Auto's grouping), each artist a focusable card; D-pad up/down moves between section rows, left/right moves within a row, and the focused card visibly scales up (tv-material3 `CardDefaults` focus behavior) with no dead focus traps. Selecting an artist opens a years grid (newest year first, "Popular" pinned first); D-pad navigation across the grid moves in the expected row/column directions. The Back button (remote) and the on-screen "← All artists" button both return to the artist screen. Confirm scrolling long rows/grids with the D-pad doesn't lose focus or visibly stutter.

## Google TV show & track browse (#226)

- [ ] `uat-064` **TV show/track browse D-pad navigation and playback stub** (Google TV / Android TV emulator or physical device) — From the years grid (#225), select a year: a shows grid opens (multi-row, newest show first), each card showing the date and venue/location. D-pad navigation moves in the expected row/column directions across the grid, with focus scaling and no dead traps, matching the years grid's feel. Selecting a show opens a track list (a single vertical D-pad lane, not a grid) grouped under set headers ("Set 1", "Set 2", "Encore" — no header at all for a tape with no real sets); each row shows position, title, and duration. Selecting a track does nothing audible yet (playback is Part 3 of #9, not yet filed) — confirm it doesn't crash or freeze focus. The remote's Back button and each screen's on-screen "← Years"/"← Shows" button both pop exactly one level (shows→years, tracks→shows), never skipping a level or exiting the app early.

## Google TV playback & Now Playing (#184)

- [ ] `uat-065` **TV Now Playing, remote transport controls, volume keys, and queue navigation** (Google TV / Android TV emulator or physical device) — Launch Couch Tour on a Google TV / Android TV device. Drill down to a show and select a track: playback begins and transitions to the Now Playing screen. Confirm:
  - **Now Playing screen:** Shows cover artwork, track title, artist and show/venue metadata, audio format badge (FLAC/MP3), and a live progress scrubber that advances during playback.
  - **Remote transport controls:** D-pad navigation can focus and activate on-screen transport buttons (Previous, Rewind 15s, Play/Pause, Fast Forward 15s, Next). Physical TV remote media keys (Play/Pause, Skip, Fast Forward, Rewind) control playback directly.
  - **Volume keys:** Hardware volume up/down/mute keys on the remote adjust the playback volume on the TV.
  - **Queue navigation:** The right-hand queue pane shows the full show queue, with the current track highlighted (`▶`). D-pad up/down scrolls through tracks, and pressing Select/OK on any track immediately plays that track.
  - **Progress & Resume:** Returning to browse while playing displays a "▶ Now Playing" button in top headers. The TV home screen displays a "Continue listening" shelf with recent in-progress shows; selecting one resumes playback at the saved track and position. Reopening a previously played show's track screen shows a "▶ Resume" button in the header that resumes at the saved position.

## CouchTourKit correctness scan & loudness leveling verification (#330)

- [ ] `uat-066` **Volume leveling sanity check after slideBlock overlap copy fix** (macOS) — `LoudnessMeter.slideBlock()` now shifts overlapping sample buffers with `memmove` rather than undefined `update(from:count:)`. In Settings → Playback, turn on "Level volume across sources". Play tracks from several shows (including audience and soundboard sources) and confirm volume leveling gain remains natural, consistent, and free of audible artifacts or sudden volume jumps.

## Volume leveling (#267, Android)

- [ ] `uat-067` **AUD/SBD leveling end-to-end** (Android) — In Settings → Playback, turn on "Level volume across sources". Play a quiet audience (AUD) tape of a show, then switch to a loud soundboard (SBD) source of the same show (Source picker): the loudness of the two should be comparable — the hot soundboard should no longer jump out, with no clicks at track boundaries. First play of a source takes a moment (30-second decode-ahead slices measured in the background) — a switch made immediately after the toggle may still play at 0 dB until the measurement lands mid-track (gain applies in place ramped over 50 ms). Repeat the comparison after both sources are cached (relaunch): the gain applies immediately at queue start.
- [ ] `uat-068` **Leveling toggle off / Cast exclusion** (Android) — Toggle "Level volume across sources" off while a leveled source is playing: loudness returns to the raw recording (0 dB) immediately without clicks or stalls. Toggle back on: the previously measured gain reapplies quickly (cache hit), without re-measuring network traffic. Start a Google Cast session with leveling enabled: the Cast receiver plays the raw stream (the receiver decodes; local AudioProcessor gain bypassed) — cast volume is controlled solely by the cast volume bar, and disconnecting returns local playback with leveling intact.

## Volume leveling post-beta (#269, Android & macOS)

- [ ] `uat-069` **Clear measured loudness action & default-off** (Android & macOS) — In Settings, verify "Level volume across sources" is OFF by default on a fresh install. Turn it on, play a show until leveling gain applies (caching the measurement). Tap "Clear measured loudness" (Android) / "Clear Measured Loudness" (macOS). Verify the "Cleared" indicator appears, playback gain resets to unity (0 dB), and subsequent playback of the show re-triggers background measurement rather than reading from cache.




## macOS sandbox data-store unification (#345)

- [ ] `uat-070` **Local install and Sparkle build share one data store** (macOS) — Quit Couch Tour, then run `macos/scripts/install.sh` (and `install-beta.sh` for the beta). Check `codesign -d --entitlements - "/Applications/Couch Tour.app"` shows `com.apple.security.app-sandbox`. On first launch, confirm favorites (including any that only existed in the old unsandboxed store, e.g. Grateful Dead), liked tracks, playback/theme settings, sync pairing and listening history are all present, with no duplicated history rows. Then install a Sparkle build over it (or vice versa) and confirm nothing swaps or vanishes. If favorites/history from the unsandboxed store are missing, the read-only sandbox exception in `project.yml` isn't taking effect (see D279).

## Android Next Tour Stop artist focus (#354)

- [ ] `uat-071` **Chip tap focuses artist** (Android) — On Home → NEXT TOUR STOP with multiple favorites, tap an artist's chip. Verify the chip highlights and the displayed show changes to that artist's next stop. Verify no dialog opens.
- [ ] `uat-072` **Header action layout and copy** (Android) — Tap the "Change tour…" action in the card header. Verify the `TourPickerDialog` opens. Evaluate whether "Change tour…" and its placement feel discoverable and fit the Ledger design language, or if they need copy/icon tweaks.
- [ ] `uat-073` **Caught-up message** (Android) — Focus an artist with no unplayed shows (or mark their whole tour played). Verify the card reads "Nothing to catch up on <artist>." Evaluate the tone and wording of this copy.
- [ ] `uat-074` **Chip double-tap clears focus** (Android) — With an artist focused, tap their highlighted chip again. Verify focus clears, the cross-artist default show returns, and the chip deselects. Check if this is discoverable enough as a way back.
- [ ] `uat-075` **Card layout with long names** (Android) — Verify that the focused card's show row (artist, date, rating, play button) still fits the card width properly for long artist names, now that the header is a `Row` and not a lone `Text`.
- [ ] **Sidebar Empty State (macOS)**: With no favorites, the sidebar shows a "Star artists to pin them here" hint under the "FAVORITE ARTISTS" header. Check that it doesn't flash on cold launch, and that the text visual weight matches the 236pt sidebar. Also verify that no row shows a "0" count (e.g. Phish row).

## Feedback diagnostics clipboard copy & prefill (#377, Android)

- [ ] `uat-076` **Feedback copies diagnostics tail to clipboard and prefills summary** (Android) — On the phone:
  - Favorite a track, reopen Library, press the Feedback button.
  - Confirm the Toast "Diagnostics copied to clipboard" is visible enough to notice without being annoying.
  - When the GitHub issue page opens in browser, confirm the prefilled body carries the unchanged `## Environment` section followed by `## Diagnostics` with library counts, last sync result, and last crash (if any).
  - Paste into the issue body under `## Log`: confirm the 200-line diagnostics tail is pasted and includes the favorite write and Library counts.
  - In Settings → ABOUT, verify "Include diagnostics" toggle is ON by default. Turn it OFF, press Feedback again: confirm no Toast appears, clipboard is untouched, and the prefilled issue URL contains no `## Diagnostics` section.

## macOS Cast & AirPlay toolbar button (#311)

- [ ] `uat-077` **Cast and AirPlay button on Home with empty player, second-device cast, and VoiceOver** (macOS) — Verify persistent Cast and AirPlay control in window toolbar:
  - **Cold launch on Home with empty player:** Launch Couch Tour on macOS with nothing playing. Confirm the Cast/AirPlay button is visible in the top-right window toolbar on Home, search, artist, show, and playlist screens.
  - **Player rail footer:** When playback begins, confirm the player rail footer shows only the volume control slider and mute toggle; no duplicate cast button is shown in the rail.
  - **Receiver discovery & AirPlay popover:** Click the toolbar button. Verify the popover opens, showing searching status or discovered Google Cast receivers (with checkmark for active receiver, and Disconnect button if active), plus the system AirPlay picker at the bottom. AirPlay speaker selection works even if no Cast receivers exist.
  - **Cast while idle:** Connect to a Cast device from the toolbar button before playing a show, then start playback. Confirm the button updates to show the filled icon and device name, with audio routing to the Cast target.
  - **VoiceOver & tooltip:** Hover over the button to confirm tooltip reads "Cast and AirPlay destinations". Enable VoiceOver and verify the button announces "Cast and AirPlay destinations".
  - **Expanded player sheet:** Open the expanded Now Playing sheet. Confirm it still displays its own Cast/AirPlay button in the footer.

## macOS tour picker entry point (#361)

- [ ] `uat-078` **Tour picker reachable from macOS Next Tour Stops card** (macOS) — On Home, find the "NEXT TOUR STOPS" card with favorite artists:
  - **Inline button & sheet presentation:** Click "Track tour…" on any artist row. Confirm `TourPickerSheet` opens for that artist.
  - **Context menu:** Right-click anywhere on the row and select "Track tour…". Confirm the sheet opens for that artist as well.
  - **Row layout:** Verify that "Track tour…" does not crowd or clip the artist name, date, rating, or play button.
  - **Save preference:** In `TourPickerSheet`, select a past year/tour (e.g. 1977 for Grateful Dead) and click Save. Verify the card updates its tour stop for that artist without requiring an app relaunch (D200/#100 refresh path).
  - **Clear preference:** Reopen the sheet for that artist, click "Clear / Default", and confirm the setting clears, the sheet dismisses, and the card updates back to default tour stops.

## Ledger redesign audit (#356)

- [ ] `uat-079` **Double window traffic lights check** (macOS) — Launch Couch Tour on macOS. Inspect the top-left corner of the sidebar (`SidebarView`) and the expanded Now Playing sheet (`ExpandedNowPlayingView`). Verify whether native macOS window traffic lights (close/minimize/zoom) overlay or visually collide with the custom drawn `TrafficLights()` circles (`SidebarView.swift:20`, `ExpandedNowPlayingView.swift:54`). Check if the custom circles are clickable or purely cosmetic, and whether both sets of traffic lights are visible at the same time in the shipped window.
- [ ] `uat-080` **Unlabeled icon button sweep with screen readers** (macOS VoiceOver & Android TalkBack) —
  - **macOS (VoiceOver, ⌘F5):** Focus the bottom Player Rail and expanded Now Playing sheet. Confirm Previous track (`backward.fill`) and Next track (`forward.fill`) transport buttons are announced appropriately (tracked under #383). Check whether any other icon-only controls (e.g. source picker, like button, add-to-playlist, compare button) lack readable labels.
  - **Android (TalkBack):** Navigate through Now Playing and Home screens with TalkBack enabled. Confirm all icon-only buttons (transport controls, like button, queue options, chip arrows) announce appropriate content descriptions and none speak generic element types or raw resource names.
- [ ] `uat-081` **Sidebar show count honesty & Phish row** (macOS) — On a clean or signed-out account with no local listening history, open the macOS sidebar. Verify that favorite artist rows never render "0 shows" or "0" (now suppressed by `formatShowCount` per #347). Specifically verify that Phish (whose catalog showCount is 0 in Relisten) renders with no show count rather than "0" or an error state.
- [ ] `uat-082` **Compare Sources popover reachability from the Player Rail** (macOS) — Play a track that has alternate sources (alternates badge visible on the TAPE row). Click the small "Compare" button next to the source name in the Player Rail (right edge). The compare-sources popover should open listing all sources sorted by rating, with the current one marked; Escape cancels and Return confirms a selection, and playback switches to the chosen source without losing position. Also verify the popover opens from the Expanded Now Playing sheet's equivalent source control. Audit note: the button is wired in code (`enterCompareSourcesMode` + `showComparePopover`) but was not exercised in a running UI by #356's code-only audit.
- [ ] `uat-083` **⌘F search focus and search route dismissal on clear (#384)** (macOS) —
  - **Keyboard shortcut (⌘F):** Press ⌘F from any screen (Home, Artist, Show detail, Library). Verify the toolbar search field immediately gains keyboard focus with blinking cursor.
  - **Auto-push on query (≥3 chars):** Type a search term (≥3 chars). Verify app automatically pushes the `.search` route and displays search results without requiring Enter.
  - **Route pop on clear:** Click the "x" clear button or delete/backspace the query until empty. Verify the Search route closes and returns to the preceding screen.
  - **Drill-down preservation:** From search results, click into a show detail screen. Clear the search query (click "x" or backspace) and verify the show detail screen remains active and is not popped.
## Android Now Playing restorations (#386)

- [ ] `uat-084` **Now Playing artwork, format badge, cast indicator** (Android) — Open Now Playing in dark and light mode on a phone. Verify the artwork tile (or cassette fallback when art is missing) is balanced with the title/tape rows and nothing is clipped on a small screen. Verify the TAPE row shows an amber FLAC badge for FLAC sources and a muted MP3 badge otherwise. Start a Cast session and verify the top bar reads "Casting to <device name>", and disappears when casting stops.

## Public phish.in playlists on macOS (#428)

- [ ] `uat-085` **Browse, play, resume, and cast a public playlist** (macOS) — From Home, open "Browse playlists", select "Phish.net Key Jams Pt 1", and confirm the author, duration, track list, search filter, and like control render. Play a track and verify audio and the playlist title in Now Playing; leave and resume it from Continue Listening. For an entry with `starts_at_second=30` and `ends_at_second=90`, verify local playback begins at 30 seconds and advances at 90 seconds. Connect to a Cast receiver before selecting that entry, then repeat; also seek within the excerpt, pause/resume, and switch playback from Mac to Cast and back. Confirm the displayed progress stays within the 60-second excerpt and the receiver advances at its end.

## Playlists in macOS search (#427)

- [ ] `uat-086` **Search finds public playlists** (macOS) — Search "middle class". Confirm a Playlists tab with a count appears and "2024's Middle Class" is listed under All and Playlists. Click it and confirm the playlist opens and plays. Filter to a non-Phish artist and confirm playlists disappear.

## macOS Library separates saved items from history (#539)

- [x] `uat-087` **Library lists saved items, History lists playback** (macOS) — Play a show without liking it. Confirm it appears in History/Continue Listening but not in Library, and that Library → Shows says "No saved shows yet" with a "Shows you've played are in History" link that opens History. Like a Relisten track (heart in the player rail or a show's track menu), reopen Library → Tracks, and confirm the row shows the track title and show date/venue (never a UUID); click it and confirm it plays. Confirm the played liked track appears in History/Continue Listening; open its row to confirm it navigates to the show, and resume it to confirm it resolves the liked track and resumes playback from its stored position. Repeat while signed in for a phish.in liked track: play it from Library → Tracks, confirm it appears in History/Continue Listening, opens to the associated show, and resumes from its stored position. Confirm local playlists and their tracks are still listed, and that category counts, search, and the sort menu still work. — **Waived by owner** (2026-10-25, #626): manual run skipped; automated evidence in docs/verification/382-macos-library.md.

## macOS Library includes phish.in account content (#540)

- [x] `uat-088` **Library shows signed-in phish.in content** (macOS) — Signed in with an account that has created/liked playlists, liked shows, and liked tracks, open Library. Confirm those appear under Playlists, Shows, and Tracks (a playlist both created and liked appears once), alongside any local items; counts, search, and sort still work, and account rows sort after local ones under Recently added. Click a playlist, show, and track and confirm each opens or plays. With Library open, sign out in Account: only the phish.in rows disappear and local items stay. Sign in again: they return. Signed out, confirm no phish.in account rows. (Offline/failed account load: local items remain, with a "Couldn't load your phish.in account content" line.) — **Waived by owner** (2026-10-25, #626): manual run skipped; automated evidence in docs/verification/382-macos-library.md.

## Open archive.org items and M3U playlists on macOS (#882)

- [ ] `uat-089` **Open, play, save and resume an archive.org item or M3U** (macOS) — Press ⌘⇧O (or Library → "Open URL…"), paste `https://archive.org/details/stnickspicks2024.flac16`, and confirm 63 tracks under four `Set N` headers; press Play and confirm audio. Paste a bad link and confirm an inline error with no navigation. Press Save, open Library, and confirm the item is listed; quit and relaunch, then resume it from Listening and confirm it opens and continues from its stored position. Repeat with the St. Nick's Picks 2026 M3U URL, edit the M3U, reopen it, and confirm the edits show.

## Open archive.org items and M3U playlists on Android (#881)

- [ ] `uat-090` **Paste, share, save, and resume an archive.org item or M3U** (Android) — Library → "Open URL", paste `https://archive.org/details/stnickspicks2024.flac16`, and confirm 63 tracks under four `Set N` headers; tap Play and confirm audio. Paste a bad link and confirm an inline error with no navigation. In Chrome (or the Internet Archive app) share an archive.org item link to Couch Tour and confirm it opens the same screen; share a non-archive link and confirm a toast. Tap Save, open Library, and confirm the item is listed (long-press removes it). Force-quit the app, then reopen the source from Listening, tap the Resume banner, and confirm playback continues at the saved track and position. Repeat with the St. Nick's Picks 2026 M3U URL, edit the M3U, reopen it, and confirm the edits show.

## macOS restores Now Playing before the network (#963)

- [ ] `uat-091` **Cold launch shows the last in-progress show, ready to play, with Wi-Fi off** (macOS) — Play a show for a minute, pause, and quit. Turn Wi-Fi off and relaunch. Confirm the player rail shows that show at the same track and position and the play button is enabled; press Play and confirm audio starts with no spinner (audio itself needs the network if it isn't buffered, but the rail and transport must be ready). Turn Wi-Fi on, wait for sync, and confirm the position isn't reset. Then open Settings → Diagnostics and confirm a `startup: now-playing ready in …ms (cache=hit)` line; compare launch-to-ready against `6a539a4cf1f59e582629343b~1` and post the before/after timings on PR #982 (not run in autonomous builds: macOS GUI app not launched). Quit with Wi-Fi on, delete `~/Library/Caches/dev.mike.couchtour/resume-meta`, relaunch, and confirm the rail first shows the show's title with "Loading…" and then the loaded show (`cache=miss`).

## macOS audio cache for resume (#965)

- [ ] `uat-092` **Resume plays from disk with Wi-Fi off** (macOS) — Play a show for a minute, pause, and wait about 30 seconds for the next track to prefetch. Quit, turn Wi-Fi off, relaunch, and press play (or the media key). Audio starts at once without buffering. Check `~/Library/Caches/dev.mike.couchtour/audio/` holds two audio files.

## Android restores Now Playing before the network (#962)

- [ ] `uat-093` **Cold launch with Wi-Fi/airplane off restores Now Playing** (Android) — Play a show for a minute, pause, and force-stop the app. Turn Wi-Fi off / enable Airplane mode and cold-launch the app. Confirm Now Playing shows the last in-progress show at its saved track and position; tap Play and confirm audio starts (once the Android audio cache (issue 964) lands). Turn Wi-Fi back on, wait for sync, and confirm the position is not reset; check Settings → Diagnostics for `startup: now-playing ready in …ms (cache=hit)`.

## Android bounded resume audio cache (#964)

- [ ] `uat-094` **Resume plays from cache with airplane mode on** (Android) — Play a show on Wi-Fi, pause, force-stop, turn on airplane mode, relaunch, tap play → audio starts from cache. On cellular, confirm no prefetch traffic happens while streaming still works.

## Android paste YouTube video or playlist URL (#1107)

- [ ] `uat-095` **Paste a YouTube video, playlist, or `watch?v=&list=` URL** (Android) — Library → "Open URL", paste a YouTube video URL, a playlist URL, and a `watch?v=…&list=…` URL. Each plays audio-only, the audio/video toggle works per item, playlists advance to the next video (starting at `v=` when given), the lock screen shows the video title and thumbnail, and after force-quitting, resuming from History reopens the playlist at the saved video.

## Android YouTube channel page from a pasted channel URL (#1110)

- [ ] `uat-096` **Paste a YouTube channel URL and browse uploads/playlists** (Android) — Library → "Open URL", paste a real channel URL (for example `https://www.youtube.com/@phish`). Check that the channel header shows the channel name, avatar, and `"N of M heard"`, uploads load oldest-first with a toggle to newest-first, playlists load and tapping a playlist opens its videos with a Play button, a tapped video plays audio with the audio/video toggle, and the heard count goes up after it finishes.

## Android YouTube channel follow, tour scope, Home row, and Next Stop (#1111)

- [ ] `uat-097` **Follow a YouTube channel, pick tour scope, and advance Next Stop** (Android & macOS) — Follow a real channel on the phone, check it appears in Home's Favorites and Next Couch Tour Stop shelf, play two of its videos to the end, and check that `"N of M heard"` and the Next Stop card advance. Also switch the channel's Tour chip to a playlist and back to Uploads, and check that the follow and heard count show on the Mac once the macOS part ships.

## macOS IFrame YouTube player surface and paste (#1108)

- [ ] `uat-098` **Paste a YouTube video, playlist, or `watch?v=&list=` URL** (macOS) — Library → "Open URL", paste a real YouTube video URL, a playlist URL, and a `watch?v=…&list=…` URL. Confirm the 16:9 video plays visibly in the Now Playing rail and in the expanded Now Playing sheet without two players running concurrently, playlists advance to the next video on their own, an embed-disabled video in a playlist is skipped with a visible inline error, the menu-bar Now Playing shows the video title and thumbnail, and after quitting and relaunching, History reopens the playlist at the saved video and position.

## macOS YouTube channel page from a pasted channel URL (#1112)

- [ ] `uat-099` **Paste a YouTube channel URL and browse uploads/playlists** (macOS) — With `youtubeAPIKey` set (`defaults write dev.mike.couchtour.mac youtubeAPIKey <key>`), press ⌘⇧O (or Library → "Open URL…") and paste a real channel URL (for example `https://www.youtube.com/@phish`). Confirm the channel header shows the channel title, thumbnail, and `"N of M heard"`, uploads load oldest-first with a toggle to newest-first, playlists load and selecting one shows its videos with a Play button (`ytlist:`), a clicked video plays in the IFrame embed, and `"N of M heard"` increases after it finishes. With `youtubeAPIKey` removed, confirm the page shows `"YouTube channel pages on Mac need a YouTube API key. See Settings / README."` instead of an empty page.

## macOS YouTube channel follow, tour scope, Home/sidebar, and Next Stop (#1113)

- [ ] `uat-100` **Follow a YouTube channel, pick tour scope, and sync across devices** (macOS & Android) — On macOS, open a YouTube channel page and click Follow; confirm it appears in Home's `FOLLOWED CHANNELS` section, in the sidebar `FAVORITE ARTISTS` list, and as a row in `NEXT TOUR STOPS` showing the oldest unheard video. Click the Next Stop row to start embed playback, and switch the channel's Tour menu to a playlist and back to Uploads, confirming `"N of M heard"` and Next Stop follow the chosen scope. Follow a channel on Android and confirm it appears on macOS Home/sidebar after sync; play two videos on one device and confirm `"N of M heard"` and the Next Stop card advance on the other.
