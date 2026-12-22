# Audit 1148: summary

> Point-in-time report (2026-12-21, issue #1148). Historical, not a description of current behavior.
> Measured on commit `c5c344d`. "Reproduced" means a throwaway unit test failed on that commit. "From reading" means it was not run. No emulator, phone or GUI runs were made.

## For the owner

1. The main weakness is remembering your place: on Android, several ordinary actions save the wrong spot, and sync then copies it to your other devices.
2. The Mac app is in better shape, because it already fixed two of the problems the Android app still has.
3. Nothing found deletes shows or likes, but a Mac that is unpaired and paired again won't upload its favorites.
4. Fixing the first three items below should remove most "it lost my place" moments.
5. The overall design is sound, and no rewrite is needed.

## Findings, ranked

| # | Finding | Platform | Issue |
|---|---|---|---|
| 1 | Opening the app re-stamps an old position as new | Android | #1154 (filed separately) |
| 2 | Going back after a resume saves the wrong place | Android | #1155 |
| 3 | A sync in progress can undo what you just did | both | #1158 |
| 4 | "Skip filler" resumes, or caches, the wrong track | both | #1156 |
| 5 | Comparing tapes overwrites your place | Android | #1157 |
| 6 | Pairing again never uploads existing favorites | macOS | #1159 |
| 7 | Two devices syncing at once can miss an update for good | server | #1160 |
| 8 | Pause ignored while loading; last seconds lost on close; removals slow to sync | Android | #1162 |
| 9 | One over-long row blocks all syncing | server | #1161 |
| 10 | Five copies of the merge code; shared test cases | server, macOS | #1163 |
| 11 | One slow test and two unused bits of code | both | #1164 |

Do #1154 and #1155 one after the other, since they change the same function, and #1163 after #1160 and #1161.

## Recommendations needing a decision

None. No finding changes what the apps look like, costs money or reverses a recorded decision.

## Reports

[Sync server](1148-sync-server.md) · [Sync in the apps](1148-sync-clients.md) · [Playback and queue](1148-playback-queue.md) · [Offline](1148-offline.md)

## How it was checked

The existing suites passed first (Android unit tests, 808 macOS package tests, 91 sync tests). Each reproduced finding then had a throwaway test asserting the right behaviour, which failed on this commit. Those tests were removed; the issues describe them. Earlier audits, closed issues and DECISIONS.md were searched so that settled questions weren't raised again. Cast hand-off and Android Auto (#1153) were not audited in depth.
