# Audit 1148: sync in the two apps

> Point-in-time report (2026-12-21, issue #1148). Historical, not a description of current behavior.
> Measured on commit `c5c344d`. "Reproduced" means a throwaway unit test failed on that commit. "From reading" means it was not run. No emulator, phone or GUI runs were made.

## Correctness

- **A sync in progress can undo what you just did, on both platforms (#1158).** Reproduced on each. Pulled progress overwrites the local row without comparing timestamps (`Sync.kt:838`, `Sync.swift:870`). The other four stores already compare them.
- **Pairing a Mac again doesn't upload its existing favorites, shows, likes or sources (#1159).** Reproduced for favorite artists; the other three share the pattern, from reading. Android isn't affected.
- **Opening the Android app re-stamps an old position as new (#1154).** Reproduced here independently: the timestamp changed with the player paused and the position unchanged. The issue was filed from other work the same evening, so it isn't filed again. The Mac had the same bug and fixed it in D211.
- **Removing a show on Android isn't pushed promptly (#1162, item 3).** From reading.

## Design: logic written twice

| Rule | Android | macOS | State |
|---|---|---|---|
| Don't save an unchanged position | missing | `ProgressRecorder` | drifted (#1154) |
| Keep the newer row on pull: progress | missing | missing | same bug twice (#1158) |
| Keep the newer row on pull: other stores | yes | yes | agrees |
| Skip re-sending pulled rows | no, sends them back | "dirty" set | drifted; the Mac's version caused #1159 |
| Find the saved track by title | external sources only | everywhere | drifted (#1156) |
| Batch the upload | one generic function | five copies | drifted (#1163) |

Sharing code between Kotlin and Swift isn't worth its cost here. Shared test cases, run by both suites, would catch this drift cheaply, and #1163 includes them.

## What to delete

An unused timestamp comparison in `NowPlayingSyncPolicy` (#1164).

## Not pursued

A device whose clock runs far ahead could delay another device's uploads, because pulled rows also advance the upload marker. It needs clocks that disagree by more than the time between listens, and phones and Macs set theirs automatically.
