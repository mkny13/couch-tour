export interface Env {
  DB: D1Database;
  /** See the `[[ratelimits]]` block in wrangler.toml, and D150. */
  PAIR_START_LIMITER: RateLimit;
  /** Per-caller cap on POST /feedback. See wrangler.toml. */
  FEEDBACK_LIMITER: RateLimit;
  /** Fine-grained PAT, issues:write on the one repo. `wrangler secret put GITHUB_TOKEN`; never in the apps. */
  GITHUB_TOKEN?: string;
  /**
   * Comma-separated sync group ids whose devices are the owner's (`wrangler secret put
   * FEEDBACK_OWNER_GROUPS`). Reports from them get the `in-app:owner` label, which starts the
   * expand-in-app-report workflow and, through it, the Mahler queue. Unset: no report is trusted.
   */
  FEEDBACK_OWNER_GROUPS?: string;
}

export interface DeviceRow {
  id: string;
  groupId: string;
  name: string;
  platform: string;
  tokenHash: string;
  tokenIssuedAt: number;
  previousTokenHash: string | null;
  previousTokenExpiresAt: number | null;
  createdAt: number;
  lastSeenAt: number | null;
  revokedAt: number | null;
}

/**
 * The 11 client columns, verbatim across Android's Progress and macOS's PlaybackProgress —
 * the wire shape both directions of `POST /sync` use.
 */
export interface ProgressFields {
  queueKey: string;
  title: string;
  subtitle: string;
  artUrl: string | null;
  trackIndex: number;
  positionMs: number;
  trackTitle: string;
  updatedAt: number;
  finished: boolean;
  dismissed: boolean;
  artist: string;
  deletedAt: number | null;
}

export interface FavoriteArtistFields {
  artistKey: string;
  updatedAt: number;
  deletedAt: number | null;
}

export interface FavoriteShowFields {
  showKey: string;
  artistKey: string;
  artistName: string;
  date: string;
  venue: string | null;
  location: string | null;
  updatedAt: number;
  deletedAt: number | null;
}

/**
 * The same row as stored in D1: SQLite has no boolean type, so `finished`/`dismissed` are
 * 0/1 here — see `toWireRow` for the conversion back to `ProgressFields`'s booleans.
 */
export interface ProgressRow extends Omit<ProgressFields, "finished" | "dismissed"> {
  groupId: string;
  finished: number;
  dismissed: number;
  seq: number;
  lastWriterDeviceId: string | null;
}

export interface FavoriteArtistRow extends FavoriteArtistFields {
  groupId: string;
  seq: number;
  lastWriterDeviceId: string | null;
}

export interface FavoriteShowRow extends FavoriteShowFields {
  groupId: string;
  seq: number;
  lastWriterDeviceId: string | null;
}

/** Wire-shape fields for a liked-track change. */
export interface LikedTrackFields {
  trackKey: string;
  backend: "relisten" | "archive" | "m3u";
  title: string;
  showDate: string;
  artistName: string;
  artistSlug: string | null;
  recordingId: string | null;
  venueName: string | null;
  durationMs: number;
  artUrl: string | null;
  streamUrl: string | null;
  sourceUrl: string | null;
  sourceTitle: string | null;
  likedAt: number;
  updatedAt: number;
  deletedAt: number | null;
}

export interface LikedTrackRow extends LikedTrackFields {
  groupId: string;
  seq: number;
  lastWriterDeviceId: string | null;
}

/** Wire-shape fields for an external-source record (archive.org item or M3U playlist URL). */
export interface ExternalSourceFields {
  queueKey: string;
  kind: "archive" | "m3u";
  value: string;
  title: string;
  saved: boolean;
  addedAt: number;
  updatedAt: number;
  deletedAt: number | null;
}

/** D1 row for `external_sources` (`saved` is 0/1 in SQLite). */
export interface ExternalSourceRow extends Omit<ExternalSourceFields, "saved"> {
  groupId: string;
  saved: number;
  seq: number;
  lastWriterDeviceId: string | null;
}
