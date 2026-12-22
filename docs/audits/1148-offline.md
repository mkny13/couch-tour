# Audit 1148: downloads and offline

> Point-in-time report (2026-12-21, issue #1148). Historical, not a description of current behavior.
> Measured on commit `c5c344d`. "Reproduced" means a throwaway unit test failed on that commit. "From reading" means it was not run. No emulator, phone or GUI runs were made.

Couch Tour has no download feature (D8). What exists is an invisible cache of the current and next track for the three most recent shows (D376, D381).

## Correctness

- **macOS: with "Skip filler" on, the cache downloads the wrong tracks (#1156).** Reproduced. For a show stopped at Ghost, it asked for Tweezer and Crowd Noise. The show still streams normally, so the only symptom is that resuming isn't instant or available offline.

## Design

- The two caches differ where the platforms do: Android keeps streamed audio, the Mac only downloads ahead. Both limits, 14 days and three shows, agree.
- Android writes any streamed track to disk and removes unwanted ones later, on pause or track change. The 1 GB cap bounds it (#1029), so no issue.

## What to delete

An unused parameter in Android's `AudioCache.desiredEntries` (#1164).

## Checked, no significant problem

Expiry, eviction when a show finishes, half-downloaded files, metered connections, and a cache miss falling back to streaming.
