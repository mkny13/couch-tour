# Audit 1148: playback and queue state

> Point-in-time report (2026-12-21, issue #1148). Historical, not a description of current behavior.
> Measured on commit `c5c344d`. "Reproduced" means a throwaway unit test failed on that commit. "From reading" means it was not run. No emulator, phone or GUI runs were made.

## Correctness

- **Android: after resuming, going back saves the wrong place (#1155).** Reproduced. Resuming at track 3 and going back to track 1 at 2:00 saved "track 3, 2:00". Rewinding from 0:45 to 0:10 still saved 0:45. The guard meant for the loading phase never ends.
- **Android: "Skip filler" resumes on the wrong track (#1156).** Reproduced. The saved number counts the shortened queue, but resume applies it to the full one.
- **Android: comparing tapes overwrites your place (#1157).** Reproduced. The Mac uses separate players and isn't affected.
- **Android: pause does nothing while a track loads, and closing the service loses the last seconds (#1162).** Both reproduced.

## Design

- **The resume target is copied onto every track in the Android queue** (`PlayerViewModel.start`). It describes one load, not each track, which is why nothing clears it. #1155 suggests holding it once in the service.
- **Saving is decided in two styles.** The Mac has one recorder that knows what it last saved. Android saves from many listeners and derives everything from the player each time. The fixes in #1154 and #1155 are small. If a third bug appears in `saveNow`, port the Mac's recorder instead of adding another guard.

## What to delete

No significant dead code found in this area.

## Checked, no significant problem on macOS

Queue rebuilds, the paused restore, resuming by title, play and pause while loading, volume leveling when the queue changes, and saving when playback ends. These were read, not run in the app.
