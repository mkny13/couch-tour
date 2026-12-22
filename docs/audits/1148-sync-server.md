# Audit 1148: sync server (`sync/`)

> Point-in-time report (2026-12-21, issue #1148). Historical, not a description of current behavior.
> Measured on commit `c5c344d`. "Reproduced" means a throwaway unit test failed on that commit. "From reading" means it was not run. No emulator, phone or GUI runs were made.

## Correctness

- **Two devices syncing at once can make one miss an update for good (#1160).** Reproduced. Sequence numbers are reserved in one database call and the rows are written in a later one. A pull that lands between them moves the other device past a row that isn't there yet. `schema.sql:166` describes the intended single batch.
- **One over-long row blocks all syncing from that device (#1161).** The rejection is reproduced: one title over 1,024 characters returns 400 for a push that also held a valid row. The endless retry is from reading.

## Design

- **Five copies of the merge function (#1163).** `index.ts:848-1280` repeats the same logic for progress, favorite artists, favorite shows, liked tracks and external sources. #1028 was a fix that some copies had missed. One table-driven function would replace them.
- **Favorites, likes and sources are sent in full on every sync.** This is deliberate: it keeps older app versions correct with a shared cursor. It costs little at one person's data size, so there is no issue. Revisit if the lists reach thousands of rows.

## What to delete

Nothing beyond the four redundant copies in #1163.

## Checked, no significant problem

Pairing, token rotation, revocation, the tombstone purge and its retention floor, the future-clock clamp, duplicate keys in one push, and the write-time timestamp guards.
