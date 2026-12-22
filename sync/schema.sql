-- Couch Tour sync backend schema (D1 / SQLite). See DECISIONS.md's sync iteration for the
-- design this implements. Applied with:
--   npm run db:migrate:local   (local dev)
--   npm run db:migrate:remote  (the real Cloudflare D1 database, once one exists)
-- Every migrate replays this whole file against a database that already has the earlier
-- tables, so each CREATE must be IF NOT EXISTS — otherwise the first existing table aborts
-- the run and anything new (tables, indexes) never lands. Column changes still need an ALTER.

-- A pair (or more) of devices that sync progress with each other. Created implicitly by the
-- first device to start a pairing.
CREATE TABLE IF NOT EXISTS groups (
    id TEXT PRIMARY KEY,
    createdAt INTEGER NOT NULL
);

-- One row per paired device. tokenHash is SHA-256 of the device's current bearer token — the
-- token itself is never stored, so a database leak yields no working credentials.
-- previousTokenHash/previousTokenExpiresAt hold the prior token through a 48h grace window
-- after rotation, so a client that crashes between receiving a new token and persisting it
-- isn't locked out — see the rotation logic in src/index.ts.
CREATE TABLE IF NOT EXISTS devices (
    id TEXT PRIMARY KEY,
    groupId TEXT NOT NULL REFERENCES groups(id),
    name TEXT NOT NULL,
    platform TEXT NOT NULL,
    tokenHash TEXT NOT NULL UNIQUE,
    tokenIssuedAt INTEGER NOT NULL,
    previousTokenHash TEXT UNIQUE,
    previousTokenExpiresAt INTEGER,
    createdAt INTEGER NOT NULL,
    lastSeenAt INTEGER,
    revokedAt INTEGER
);
CREATE INDEX IF NOT EXISTS devices_previousTokenHash ON devices(previousTokenHash);
CREATE INDEX IF NOT EXISTS devices_group_revoked ON devices(groupId, revokedAt, id, name, platform, createdAt, lastSeenAt);

-- A short-lived pairing code, single-use, looked up by the code alone (D127) — no separate
-- pairing id, so a human can type the whole thing. codeHash is SHA-256 of the code shown on
-- screen, same reasoning as devices.tokenHash: a leaked database row can't be used to claim a
-- pairing after the fact. No per-row attempt counter either — the code space (8 base32
-- characters, ~10^12 possibilities) against a 10-minute TTL is the actual defense.
CREATE TABLE IF NOT EXISTS pairings (
    id TEXT PRIMARY KEY,
    groupId TEXT NOT NULL REFERENCES groups(id),
    codeHash TEXT NOT NULL,
    expiresAt INTEGER NOT NULL,
    claimedAt INTEGER
);
CREATE INDEX IF NOT EXISTS pairings_codeHash ON pairings(codeHash);

-- The synced progress rows: the 11 client columns verbatim (queueKey, title, subtitle,
-- artUrl, trackIndex, positionMs, trackTitle, updatedAt, finished, dismissed, artist), plus
-- deletedAt (the tombstone both clients already write locally), plus two server-only fields:
-- seq, the monotonic per-group ordering cursor sync clients page through, and
-- lastWriterDeviceId, kept for display/debugging only — conflict resolution itself is
-- row-level last-write-wins on updatedAt, with seq as the tie-break.
CREATE TABLE IF NOT EXISTS progress (
    groupId TEXT NOT NULL REFERENCES groups(id),
    queueKey TEXT NOT NULL,
    title TEXT NOT NULL,
    subtitle TEXT NOT NULL,
    artUrl TEXT,
    trackIndex INTEGER NOT NULL,
    positionMs INTEGER NOT NULL,
    trackTitle TEXT NOT NULL,
    updatedAt INTEGER NOT NULL,
    finished INTEGER NOT NULL,
    dismissed INTEGER NOT NULL,
    artist TEXT NOT NULL,
    deletedAt INTEGER,
    seq INTEGER NOT NULL,
    lastWriterDeviceId TEXT,
    PRIMARY KEY (groupId, queueKey)
);
CREATE INDEX IF NOT EXISTS progress_seq ON progress(groupId, seq);
CREATE INDEX IF NOT EXISTS progress_deletedAt_seq ON progress(deletedAt, groupId, seq);

-- Synced favorite artists. Same tombstone and seq semantics as progress: a removed favorite
-- must replicate across devices, and every accepted write gets a group-wide seq so clients
-- can page by one cursor.
-- (#570: prod never got this table because the deploy's change check skipped migrations; this
-- comment edit makes the fixed check run the idempotent migration once.)
CREATE TABLE IF NOT EXISTS favorite_artists (
    groupId TEXT NOT NULL REFERENCES groups(id),
    artistKey TEXT NOT NULL,
    updatedAt INTEGER NOT NULL,
    deletedAt INTEGER,
    seq INTEGER NOT NULL,
    lastWriterDeviceId TEXT,
    PRIMARY KEY (groupId, artistKey)
);
CREATE INDEX IF NOT EXISTS favorite_artists_seq ON favorite_artists(groupId, seq);
CREATE INDEX IF NOT EXISTS favorite_artists_deletedAt_seq ON favorite_artists(deletedAt, groupId, seq);

-- Synced favorite shows (#915). Same tombstone and seq semantics as favorite_artists.
-- showKey is "<artistKey>/<YYYY-MM-DD>", so one date for two artists is two rows.
CREATE TABLE IF NOT EXISTS favorite_shows (
    groupId TEXT NOT NULL REFERENCES groups(id),
    showKey TEXT NOT NULL,
    artistKey TEXT NOT NULL,
    artistName TEXT NOT NULL,
    date TEXT NOT NULL,
    venue TEXT,
    location TEXT,
    updatedAt INTEGER NOT NULL,
    deletedAt INTEGER,
    seq INTEGER NOT NULL,
    lastWriterDeviceId TEXT,
    PRIMARY KEY (groupId, showKey)
);
CREATE INDEX IF NOT EXISTS favorite_shows_seq ON favorite_shows(groupId, seq);
CREATE INDEX IF NOT EXISTS favorite_shows_deletedAt_seq ON favorite_shows(deletedAt, groupId, seq);

-- Synced liked tracks (Relisten, archive.org, M3U). Same tombstone and seq semantics as
-- favorite_shows: a removed like must replicate across devices, and every accepted write
-- gets a group-wide seq so clients can page by one cursor.
-- (#960) trackKey is backend-specific: Relisten tracks keep their existing UUID,
-- archive.org tracks use "archive:<identifier>/<file>", and M3U tracks use
-- "m3u:<sha256hex(trimmed playlist URL)>/<0-based entry index>".
-- phish.in account likes are NOT in this table; they live on the phish.in account.
CREATE TABLE IF NOT EXISTS liked_tracks (
    groupId TEXT NOT NULL REFERENCES groups(id),
    trackKey TEXT NOT NULL,
    backend TEXT NOT NULL,
    title TEXT NOT NULL,
    showDate TEXT NOT NULL,
    artistName TEXT NOT NULL,
    artistSlug TEXT,
    recordingId TEXT,
    venueName TEXT,
    durationMs INTEGER NOT NULL,
    artUrl TEXT,
    streamUrl TEXT,
    sourceUrl TEXT,
    sourceTitle TEXT,
    likedAt INTEGER NOT NULL,
    updatedAt INTEGER NOT NULL,
    deletedAt INTEGER,
    seq INTEGER NOT NULL,
    lastWriterDeviceId TEXT,
    PRIMARY KEY (groupId, trackKey)
);
CREATE INDEX IF NOT EXISTS liked_tracks_seq ON liked_tracks(groupId, seq);
CREATE INDEX IF NOT EXISTS liked_tracks_deletedAt_seq ON liked_tracks(deletedAt, groupId, seq);

-- Synced external sources (archive.org items and M3U playlist URLs, #1085).
-- m3u: progress rows only carry a SHA-256 hash of the playlist URL as queueKey, so syncing
-- external_sources lets other signed-in devices resolve the hash back to the URL.
CREATE TABLE IF NOT EXISTS external_sources (
    groupId TEXT NOT NULL REFERENCES groups(id),
    queueKey TEXT NOT NULL,
    kind TEXT NOT NULL,
    value TEXT NOT NULL,
    title TEXT NOT NULL,
    saved INTEGER NOT NULL,
    addedAt INTEGER NOT NULL,
    updatedAt INTEGER NOT NULL,
    deletedAt INTEGER,
    seq INTEGER NOT NULL,
    lastWriterDeviceId TEXT,
    PRIMARY KEY (groupId, queueKey)
);
CREATE INDEX IF NOT EXISTS external_sources_seq ON external_sources(groupId, seq);
CREATE INDEX IF NOT EXISTS external_sources_deletedAt_seq ON external_sources(deletedAt, groupId, seq);

-- The seq counter itself, one row per group. Allocated with a single
-- `UPDATE seqs SET next = next + ? WHERE groupId = ?` (reserveSeqs in index.ts) — D1 has no interactive
-- transactions, so the counter bump and the row writes it labels both go in one db.batch()
-- rather than a read-then-write across two round trips, which would race.
--
-- retentionFloorSeq is the seq below which a client's `since` cursor can no longer be
-- trusted, because tombstoned rows below it may have been purged already — a stale-cursor
-- client would then miss a delete instead of seeing it, and silently resurrect the row on its
-- next push. `since` is a seq value, not a timestamp, so this floor has to live on the same
-- scale rather than being compared against wall-clock time. The floor is raised by the
-- daily 180-day tombstone-purge job (see purgeOldTombstones in src/index.ts).
CREATE TABLE IF NOT EXISTS seqs (
    groupId TEXT PRIMARY KEY REFERENCES groups(id),
    next INTEGER NOT NULL,
    retentionFloorSeq INTEGER NOT NULL DEFAULT 0
);
