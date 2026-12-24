import { authenticate } from "./auth";
import { randomId, randomPairingCode, randomToken, sha256Hex } from "./crypto";
import type {
  DeviceRow,
  Env,
  ExternalSourceFields,
  ExternalSourceRow,
  FavoriteArtistFields,
  FavoriteArtistRow,
  FavoriteShowFields,
  FavoriteShowRow,
  LikedTrackFields,
  LikedTrackRow,
  ProgressFields,
  ProgressRow,
} from "./types";

const PAIRING_TTL_MS = 10 * 60 * 1000;
const TOKEN_ROTATION_AGE_MS = 90 * 24 * 60 * 60 * 1000;
const TOKEN_GRACE_MS = 48 * 60 * 60 * 1000;
const FUTURE_CLOCK_CLAMP_MS = 24 * 60 * 60 * 1000;
const TOMBSTONE_RETENTION_MS = 180 * 24 * 60 * 60 * 1000;

/**
 * Request-shape limits. Workers will happily hand us a 100 MB body (that's the account-plan
 * default), and `changes` used to be an unbounded array cast straight to `ProgressFields[]`
 * and written to D1 — so these are the only thing standing between a malformed or hostile
 * push and the database.
 *
 * MAX_CHANGES_PER_SYNC is a product limit, not a platform one: both clients chunk their
 * pushes below it (see `MAX_PUSH_BATCH` on either side), so a client only trips this by
 * being broken or hostile. KEY_LOOKUP_CHUNK is the platform one — D1 allows at most 100
 * bound parameters per query, and the pre-push existence lookup binds one per queueKey plus
 * the groupId. Before chunking, any push of 100+ rows died on `D1_ERROR: too many SQL
 * variables`, which a first pair with a long listening history hit for real.
 */
const MAX_SYNC_BODY_BYTES = 2 * 1024 * 1024;
const MAX_CHANGES_PER_SYNC = 500;
const KEY_LOOKUP_CHUNK = 90;

/** Bounds on individual field sizes, so one row can't approach D1's 2 MB per-row ceiling. */
const MAX_QUEUE_KEY_CHARS = 512;
const MAX_TEXT_CHARS = 1024;

function json(data: unknown, status = 200, headers: Record<string, string> = {}): Response {
  return new Response(JSON.stringify(data), {
    status,
    headers: { "content-type": "application/json", ...headers },
  });
}

function badRequest(message: string): Response {
  return json({ error: message }, 400);
}

function tooLarge(message: string): Response {
  return json({ error: message }, 413);
}

/** The pairing routes take two short strings; nothing legitimate comes near this. */
const MAX_PAIR_BODY_BYTES = 4 * 1024;
const MAX_DEVICE_NAME_CHARS = 128;
const MAX_PLATFORM_CHARS = 32;

class BodyTooLargeError extends Error {}

/**
 * Reads at most `maxBytes` of body, counting as it streams. Content-Length is only a hint (absent
 * on chunked uploads), so the cap has to be enforced on the bytes actually received — otherwise a
 * chunked request, including an unauthenticated /pair/* one, is bounded only by the platform limit.
 * Throws BodyTooLargeError past the cap; returns null for an unparseable body.
 */
async function readJson<T>(request: Request, maxBytes: number): Promise<T | null> {
  const declared = Number(request.headers.get("content-length") ?? "");
  if (Number.isFinite(declared) && declared > maxBytes) throw new BodyTooLargeError();
  if (!request.body) return null;

  const reader = request.body.getReader();
  const chunks: Uint8Array[] = [];
  let received = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    received += value.byteLength;
    if (received > maxBytes) {
      await reader.cancel();
      throw new BodyTooLargeError();
    }
    chunks.push(value);
  }
  const bytes = new Uint8Array(received);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  try {
    return JSON.parse(new TextDecoder().decode(bytes)) as T;
  } catch {
    return null;
  }
}

/** Device name + platform, length-capped: they're stored as-is and /pair/start is unauthenticated. */
function deviceLabels(body: { deviceName?: unknown; platform?: unknown } | null): { deviceName: string; platform: string } | null {
  if (typeof body?.deviceName !== "string" || typeof body?.platform !== "string") return null;
  if (body.deviceName.length > MAX_DEVICE_NAME_CHARS || body.platform.length > MAX_PLATFORM_CHARS) return null;
  return { deviceName: body.deviceName, platform: body.platform };
}

// -------------------------------------------------------------- pairing

interface PairStartBody {
  deviceName?: unknown;
  platform?: unknown;
}

/**
 * Bootstraps a new group + device when called with no token (the very first pairing), or
 * mints a new pairing code inside the caller's existing group when called with one (adding a
 * further device). Either way it returns a short-lived code for the other device to claim.
 */
async function handlePairStart(request: Request, env: Env): Promise<Response> {
  let body: PairStartBody | null;
  try {
    body = await readJson<PairStartBody>(request, MAX_PAIR_BODY_BYTES);
  } catch (e) {
    if (e instanceof BodyTooLargeError) return tooLarge(`request body exceeds ${MAX_PAIR_BODY_BYTES} bytes`);
    throw e;
  }
  const caller = await authenticate(request, env);

  let groupId: string;
  let bootstrapped: { deviceId: string; deviceToken: string } | null = null;

  if (caller) {
    groupId = caller.groupId;
  } else {
    // Only the unauthenticated branch is limited: this is the one path where a caller with no
    // credentials makes the database grow, four rows at a time (D150). An authenticated device
    // minting an extra pairing code is already bounded by owning a token we can revoke.
    const ip = request.headers.get("CF-Connecting-IP") ?? "unknown";
    const { success } = await env.PAIR_START_LIMITER.limit({ key: `pair-start:${ip}` });
    if (!success) return json({ error: "too many pairing attempts; try again shortly" }, 429);

    const labels = deviceLabels(body);
    if (!labels) {
      return badRequest(
        `deviceName (max ${MAX_DEVICE_NAME_CHARS} chars) and platform (max ${MAX_PLATFORM_CHARS}) are required to start a new group`
      );
    }
    const now = Date.now();
    groupId = randomId();
    const deviceId = randomId();
    const token = randomToken();
    const tokenHash = await sha256Hex(token);

    await env.DB.batch([
      env.DB.prepare("INSERT INTO groups (id, createdAt) VALUES (?, ?)").bind(groupId, now),
      env.DB.prepare("INSERT INTO seqs (groupId, next) VALUES (?, 1)").bind(groupId),
      env.DB.prepare(
        `INSERT INTO devices (id, groupId, name, platform, tokenHash, tokenIssuedAt, createdAt)
         VALUES (?, ?, ?, ?, ?, ?, ?)`
      ).bind(deviceId, groupId, labels.deviceName, labels.platform, tokenHash, now, now),
    ]);

    bootstrapped = { deviceId, deviceToken: token };
  }

  const now = Date.now();
  const code = randomPairingCode();
  const codeHash = await sha256Hex(code);
  const expiresAt = now + PAIRING_TTL_MS;

  await env.DB.prepare(
    "INSERT INTO pairings (id, groupId, codeHash, expiresAt) VALUES (?, ?, ?, ?)"
  )
    .bind(randomId(), groupId, codeHash, expiresAt)
    .run();

  return json({ code, expiresAt, ...bootstrapped });
}

interface PairClaimBody {
  code?: unknown;
  deviceName?: unknown;
  platform?: unknown;
}

interface PairingRow {
  id: string;
  groupId: string;
  codeHash: string;
  expiresAt: number;
  claimedAt: number | null;
}

/**
 * The second device redeems the code the first device showed, and gets its own token back.
 * Looked up by the code alone — no separate pairing id, so a human can type the whole thing
 * (D127 supersedes D122's pairingId+code design, which a UUID makes untypeable). Brute-forcing
 * is impractical on its own terms: 8 base32 characters is roughly 10^12 possibilities against
 * a 10-minute window, so no separate attempt-counting is needed on top of that.
 */
async function handlePairClaim(request: Request, env: Env): Promise<Response> {
  let body: PairClaimBody | null;
  try {
    body = await readJson<PairClaimBody>(request, MAX_PAIR_BODY_BYTES);
  } catch (e) {
    if (e instanceof BodyTooLargeError) return tooLarge(`request body exceeds ${MAX_PAIR_BODY_BYTES} bytes`);
    throw e;
  }
  const labels = deviceLabels(body);
  if (typeof body?.code !== "string" || body.code.length > 64 || !labels) {
    return badRequest("code, deviceName (max 128 chars), and platform (max 32) are required");
  }

  const codeHash = await sha256Hex(body.code);
  const pairing = await env.DB.prepare("SELECT * FROM pairings WHERE codeHash = ?")
    .bind(codeHash)
    .first<PairingRow>();
  if (!pairing) return json({ error: "incorrect code" }, 401);

  const now = Date.now();
  if (now > pairing.expiresAt) return json({ error: "pairing expired" }, 410);

  const claimResult = await env.DB.prepare(
    "UPDATE pairings SET claimedAt = ? WHERE id = ? AND claimedAt IS NULL RETURNING id"
  )
    .bind(now, pairing.id)
    .first<{ id: string }>();

  if (!claimResult) return json({ error: "pairing already claimed" }, 410);

  const deviceId = randomId();
  const token = randomToken();
  const tokenHash = await sha256Hex(token);

  await env.DB.prepare(
    `INSERT INTO devices (id, groupId, name, platform, tokenHash, tokenIssuedAt, createdAt)
     VALUES (?, ?, ?, ?, ?, ?, ?)`
  ).bind(deviceId, pairing.groupId, labels.deviceName, labels.platform, tokenHash, now, now).run();

  return json({ deviceId, deviceToken: token });
}

// ----------------------------------------------------------------- sync

interface SyncBody {
  since?: unknown;
  changes?: unknown;
  favoriteArtistChanges?: unknown;
  favoriteShowChanges?: unknown;
  likedTrackChanges?: unknown;
  externalSourceChanges?: unknown;
}

// ------------------------------------------------------- incoming change validation

function isSafeInt(value: unknown): value is number {
  return typeof value === "number" && Number.isSafeInteger(value);
}

function text(value: unknown, field: string, max: number): string {
  if (typeof value !== "string") throw new ValidationError(`${field} must be a string`);
  if (value.length > max) throw new ValidationError(`${field} exceeds ${max} characters`);
  return value;
}

function optionalText(value: unknown, field: string, max: number): string | null {
  if (value === null || value === undefined) return null;
  return text(value, field, max);
}

function int(value: unknown, field: string): number {
  if (!isSafeInt(value)) throw new ValidationError(`${field} must be an integer`);
  return value;
}

/** `trackIndex`, `positionMs`, and `deletedAt` (an epoch ms timestamp) are never negative. */
function nonNegativeInt(value: unknown, field: string): number {
  const n = int(value, field);
  if (n < 0) throw new ValidationError(`${field} must not be negative`);
  return n;
}

function optionalNonNegativeInt(value: unknown, field: string): number | null {
  if (value === null || value === undefined) return null;
  return nonNegativeInt(value, field);
}

function bool(value: unknown, field: string): boolean {
  if (typeof value !== "boolean") throw new ValidationError(`${field} must be a boolean`);
  return value;
}

/** Thrown by the field helpers above and turned into a 400 by `handleSync`. */
class ValidationError extends Error {}

/**
 * Validates one incoming change, field by field. `handleSync` used to cast the whole array
 * `as ProgressFields[]` and hand it to D1 — a lie the type system happily accepted, since
 * nothing had actually checked the wire data. A row with a numeric `title` or a missing
 * `queueKey` would then either write nonsense or throw inside `.bind()` and 500 the endpoint.
 *
 * Absent nullable fields are normalized to explicit null here rather than in
 * `applyIncomingChanges`: both clients omit null-valued optionals by default
 * (kotlinx.serialization only writes properties differing from their default without
 * `encodeDefaults`; Swift's synthesized `Codable` uses `encodeIfPresent`), and D1's `.bind()`
 * rejects `undefined` outright.
 */
function parseProgressFields(value: unknown, index: number): ProgressFields {
  if (typeof value !== "object" || value === null || Array.isArray(value)) {
    throw new ValidationError(`changes[${index}] must be an object`);
  }
  const c = value as Record<string, unknown>;
  const at = (field: string) => `changes[${index}].${field}`;

  const queueKey = text(c.queueKey, at("queueKey"), MAX_QUEUE_KEY_CHARS);
  if (queueKey.length === 0) throw new ValidationError(`${at("queueKey")} must not be empty`);

  return {
    queueKey,
    title: text(c.title, at("title"), MAX_TEXT_CHARS),
    subtitle: text(c.subtitle, at("subtitle"), MAX_TEXT_CHARS),
    artUrl: optionalText(c.artUrl, at("artUrl"), MAX_TEXT_CHARS),
    trackIndex: nonNegativeInt(c.trackIndex, at("trackIndex")),
    positionMs: nonNegativeInt(c.positionMs, at("positionMs")),
    trackTitle: text(c.trackTitle, at("trackTitle"), MAX_TEXT_CHARS),
    updatedAt: int(c.updatedAt, at("updatedAt")),
    finished: bool(c.finished, at("finished")),
    dismissed: bool(c.dismissed, at("dismissed")),
    artist: text(c.artist, at("artist"), MAX_TEXT_CHARS),
    deletedAt: optionalNonNegativeInt(c.deletedAt, at("deletedAt")),
  };
}

function parseFavoriteArtistFields(value: unknown, index: number): FavoriteArtistFields {
  if (typeof value !== "object" || value === null || Array.isArray(value)) {
    throw new ValidationError(`favoriteArtistChanges[${index}] must be an object`);
  }
  const c = value as Record<string, unknown>;
  const at = (field: string) => `favoriteArtistChanges[${index}].${field}`;
  const artistKey = text(c.artistKey, at("artistKey"), MAX_QUEUE_KEY_CHARS);
  if (artistKey.length === 0) throw new ValidationError(`${at("artistKey")} must not be empty`);
  return {
    artistKey,
    updatedAt: int(c.updatedAt, at("updatedAt")),
    deletedAt: optionalNonNegativeInt(c.deletedAt, at("deletedAt")),
  };
}

const SHOW_DATE_RE = /^\d{4}-\d{2}-\d{2}$/;
const MAX_SHOW_KEY_CHARS = 200;

function parseFavoriteShowFields(value: unknown, index: number): FavoriteShowFields {
  if (typeof value !== "object" || value === null || Array.isArray(value)) {
    throw new ValidationError(`favoriteShowChanges[${index}] must be an object`);
  }
  const c = value as Record<string, unknown>;
  const at = (field: string) => `favoriteShowChanges[${index}].${field}`;
  const artistKey = text(c.artistKey, at("artistKey"), MAX_QUEUE_KEY_CHARS);
  if (artistKey.length === 0) throw new ValidationError(`${at("artistKey")} must not be empty`);
  const date = text(c.date, at("date"), MAX_TEXT_CHARS);
  if (!SHOW_DATE_RE.test(date)) throw new ValidationError(`${at("date")} must be YYYY-MM-DD`);
  const showKey = text(c.showKey, at("showKey"), MAX_SHOW_KEY_CHARS);
  if (showKey.length === 0) throw new ValidationError(`${at("showKey")} must not be empty`);
  if (showKey !== `${artistKey}/${date}`) {
    throw new ValidationError(`${at("showKey")} must equal artistKey + "/" + date`);
  }
  return {
    showKey,
    artistKey,
    artistName: text(c.artistName, at("artistName"), MAX_TEXT_CHARS),
    date,
    venue: optionalText(c.venue, at("venue"), MAX_TEXT_CHARS),
    location: optionalText(c.location, at("location"), MAX_TEXT_CHARS),
    updatedAt: int(c.updatedAt, at("updatedAt")),
    deletedAt: optionalNonNegativeInt(c.deletedAt, at("deletedAt")),
  };
}

const MAX_TRACK_KEY_CHARS = 600;
const MAX_URL_CHARS = 2000;

function parseLikedTrackFields(value: unknown, index: number): LikedTrackFields {
  if (typeof value !== "object" || value === null || Array.isArray(value)) {
    throw new ValidationError(`likedTrackChanges[${index}] must be an object`);
  }
  const c = value as Record<string, unknown>;
  const at = (field: string) => `likedTrackChanges[${index}].${field}`;

  const trackKey = text(c.trackKey, at("trackKey"), MAX_TRACK_KEY_CHARS);
  if (trackKey.length === 0) throw new ValidationError(`${at("trackKey")} must not be empty`);

  const backend = text(c.backend, at("backend"), 32);
  if (backend !== "relisten" && backend !== "archive" && backend !== "m3u") {
    throw new ValidationError(`${at("backend")} must be relisten, archive, or m3u`);
  }
  if ((backend === "archive") !== trackKey.startsWith("archive:")) {
    throw new ValidationError(`${at("trackKey")} must start with "archive:" iff backend is "archive"`);
  }
  if ((backend === "m3u") !== trackKey.startsWith("m3u:")) {
    throw new ValidationError(`${at("trackKey")} must start with "m3u:" iff backend is "m3u"`);
  }

  return {
    trackKey,
    backend,
    title: text(c.title, at("title"), MAX_TEXT_CHARS),
    showDate: text(c.showDate, at("showDate"), MAX_TEXT_CHARS),
    artistName: text(c.artistName, at("artistName"), MAX_TEXT_CHARS),
    artistSlug: optionalText(c.artistSlug, at("artistSlug"), MAX_TEXT_CHARS),
    recordingId: optionalText(c.recordingId, at("recordingId"), MAX_TEXT_CHARS),
    venueName: optionalText(c.venueName, at("venueName"), MAX_TEXT_CHARS),
    durationMs: nonNegativeInt(c.durationMs, at("durationMs")),
    artUrl: optionalText(c.artUrl, at("artUrl"), MAX_URL_CHARS),
    streamUrl: optionalText(c.streamUrl, at("streamUrl"), MAX_URL_CHARS),
    sourceUrl: optionalText(c.sourceUrl, at("sourceUrl"), MAX_URL_CHARS),
    sourceTitle: optionalText(c.sourceTitle, at("sourceTitle"), MAX_TEXT_CHARS),
    likedAt: nonNegativeInt(c.likedAt, at("likedAt")),
    updatedAt: nonNegativeInt(c.updatedAt, at("updatedAt")),
    deletedAt: optionalNonNegativeInt(c.deletedAt, at("deletedAt")),
  };
}

function parseExternalSourceFields(value: unknown, index: number): ExternalSourceFields {
  if (typeof value !== "object" || value === null || Array.isArray(value)) {
    throw new ValidationError(`externalSourceChanges[${index}] must be an object`);
  }
  const c = value as Record<string, unknown>;
  const at = (field: string) => `externalSourceChanges[${index}].${field}`;

  const queueKey = text(c.queueKey, at("queueKey"), MAX_QUEUE_KEY_CHARS);
  if (queueKey.length === 0) throw new ValidationError(`${at("queueKey")} must not be empty`);

  const kind = text(c.kind, at("kind"), 32);
  if (kind !== "archive" && kind !== "m3u") {
    throw new ValidationError(`${at("kind")} must be archive or m3u`);
  }
  if ((kind === "archive") !== queueKey.startsWith("archive:")) {
    throw new ValidationError(`${at("queueKey")} must start with "archive:" iff kind is "archive"`);
  }
  if ((kind === "m3u") !== queueKey.startsWith("m3u:")) {
    throw new ValidationError(`${at("queueKey")} must start with "m3u:" iff kind is "m3u"`);
  }

  const sourceValue = text(c.value, at("value"), MAX_URL_CHARS);
  if (sourceValue.length === 0) throw new ValidationError(`${at("value")} must not be empty`);

  return {
    queueKey,
    kind,
    value: sourceValue,
    title: text(c.title, at("title"), MAX_TEXT_CHARS),
    saved: bool(c.saved, at("saved")),
    addedAt: nonNegativeInt(c.addedAt, at("addedAt")),
    updatedAt: nonNegativeInt(c.updatedAt, at("updatedAt")),
    deletedAt: optionalNonNegativeInt(c.deletedAt, at("deletedAt")),
  };
}

/**
 * Validates one array of incoming changes, skipping rows that fail `ValidationError` and
 * recording their key (or `<table>[<index>]` when the key is missing, empty, or not a string)
 * into `skippedKeys`.
 */
function parseRows<T>(
  rows: unknown[],
  table: string,
  keyField: string,
  parse: (value: unknown, index: number) => T,
  skippedKeys: string[]
): T[] {
  const valid: T[] = [];
  for (let i = 0; i < rows.length; i++) {
    const row = rows[i];
    try {
      valid.push(parse(row, i));
    } catch (e) {
      if (!(e instanceof ValidationError)) throw e;
      const rawKey =
        typeof row === "object" && row !== null && !Array.isArray(row)
          ? (row as Record<string, unknown>)[keyField]
          : undefined;
      skippedKeys.push(typeof rawKey === "string" && rawKey.length > 0 ? rawKey : `${table}[${i}]`);
    }
  }
  return valid;
}

/**
 * Validates the /sync request body into `{ since, incoming, ... }`, or returns the 4xx Response to send.
 * Content-Length is only a hint (absent on chunked uploads), so `readJson` enforces the byte cap on
 * what actually arrives; MAX_CHANGES_PER_SYNC is what bounds the D1 work either way.
 */
async function parseSyncRequest(
  request: Request
): Promise<
  | {
      since: number;
      incoming: ProgressFields[];
      incomingFavorites: FavoriteArtistFields[];
      favoritesAware: boolean;
      incomingShows: FavoriteShowFields[];
      favoriteShowsAware: boolean;
      incomingLikedTracks: LikedTrackFields[];
      likedTracksAware: boolean;
      incomingExternalSources: ExternalSourceFields[];
      externalSourcesAware: boolean;
      skippedKeys: string[];
    }
  | Response
> {
  let body: SyncBody | null;
  try {
    body = await readJson<SyncBody>(request, MAX_SYNC_BODY_BYTES);
  } catch (e) {
    if (e instanceof BodyTooLargeError) return tooLarge(`request body exceeds ${MAX_SYNC_BODY_BYTES} bytes`);
    throw e;
  }
  if (!isSafeInt(body?.since) || !Array.isArray(body?.changes)) {
    return badRequest("since (integer) and changes (array) are required");
  }
  const since = body.since;
  if (since < 0) return badRequest("since must not be negative");

  if (body.changes.length > MAX_CHANGES_PER_SYNC) {
    return tooLarge(`changes exceeds ${MAX_CHANGES_PER_SYNC} entries; push in smaller batches`);
  }
  if (body.favoriteArtistChanges !== undefined && !Array.isArray(body.favoriteArtistChanges)) {
    return badRequest("favoriteArtistChanges must be an array when present");
  }
  if ((body.favoriteArtistChanges?.length ?? 0) > MAX_CHANGES_PER_SYNC) {
    return tooLarge(
      `favoriteArtistChanges exceeds ${MAX_CHANGES_PER_SYNC} entries; push in smaller batches`
    );
  }

  if (body.favoriteShowChanges !== undefined && !Array.isArray(body.favoriteShowChanges)) {
    return badRequest("favoriteShowChanges must be an array when present");
  }
  if ((body.favoriteShowChanges?.length ?? 0) > MAX_CHANGES_PER_SYNC) {
    return tooLarge(
      `favoriteShowChanges exceeds ${MAX_CHANGES_PER_SYNC} entries; push in smaller batches`
    );
  }

  if (body.likedTrackChanges !== undefined && !Array.isArray(body.likedTrackChanges)) {
    return badRequest("likedTrackChanges must be an array when present");
  }
  if ((body.likedTrackChanges?.length ?? 0) > MAX_CHANGES_PER_SYNC) {
    return tooLarge(
      `likedTrackChanges exceeds ${MAX_CHANGES_PER_SYNC} entries; push in smaller batches`
    );
  }

  if (body.externalSourceChanges !== undefined && !Array.isArray(body.externalSourceChanges)) {
    return badRequest("externalSourceChanges must be an array when present");
  }
  if ((body.externalSourceChanges?.length ?? 0) > MAX_CHANGES_PER_SYNC) {
    return tooLarge(
      `externalSourceChanges exceeds ${MAX_CHANGES_PER_SYNC} entries; push in smaller batches`
    );
  }

  const skippedKeys: string[] = [];
  const incoming = parseRows(body.changes, "progress", "queueKey", parseProgressFields, skippedKeys);
  const incomingFavorites = parseRows(
    body.favoriteArtistChanges ?? [],
    "favorite_artists",
    "artistKey",
    parseFavoriteArtistFields,
    skippedKeys
  );
  const incomingShows = parseRows(
    body.favoriteShowChanges ?? [],
    "favorite_shows",
    "showKey",
    parseFavoriteShowFields,
    skippedKeys
  );
  const incomingLikedTracks = parseRows(
    body.likedTrackChanges ?? [],
    "liked_tracks",
    "trackKey",
    parseLikedTrackFields,
    skippedKeys
  );
  const incomingExternalSources = parseRows(
    body.externalSourceChanges ?? [],
    "external_sources",
    "queueKey",
    parseExternalSourceFields,
    skippedKeys
  );
  // Clients that know about favorites always send the field, even empty (Android encodes
  // defaults, Swift's synthesized Encodable does too); older clients never do.
  return {
    since,
    incoming,
    incomingFavorites,
    favoritesAware: body.favoriteArtistChanges !== undefined,
    incomingShows,
    // Independent of favoritesAware: a client that knows artists but not shows must not get the field.
    favoriteShowsAware: body.favoriteShowChanges !== undefined,
    incomingLikedTracks,
    likedTracksAware: body.likedTrackChanges !== undefined,
    incomingExternalSources,
    externalSourcesAware: body.externalSourceChanges !== undefined,
    skippedKeys,
  };
}

/**
 * Issues a fresh token when the current one is old, or when the client is still using the previous
 * token (it missed the response containing the new one). Returns the headers to send back.
 */
async function rotateTokenIfDue(
  env: Env,
  device: DeviceRow,
  requestTokenHash: string,
  now: number
): Promise<Record<string, string>> {
  const usingPreviousToken = device.previousTokenHash === requestTokenHash;
  if (now - device.tokenIssuedAt <= TOKEN_ROTATION_AGE_MS && !usingPreviousToken) return {};

  const newToken = randomToken();
  const newHash = await sha256Hex(newToken);
  // Conditional on the tokenHash this request read: two concurrent requests that both saw the
  // row as due would otherwise both rotate, and the second write would orphan the token the
  // first handed back — a client keeping that one is then unlinked (#832). The loser sends
  // no header; whatever token its client holds is still current or in grace.
  const result = await env.DB.prepare(
    `UPDATE devices
     SET previousTokenHash = ?, previousTokenExpiresAt = ?,
         tokenHash = ?, tokenIssuedAt = ?
     WHERE id = ? AND tokenHash = ?`
  )
    .bind(requestTokenHash, now + TOKEN_GRACE_MS, newHash, now, device.id, device.tokenHash)
    .run();
  if (result.meta.changes === 0) return {};
  return { "X-Sync-Token-Rotated": newToken };
}

/**
 * Push-then-pull in one round trip. Incoming changes are merged with row-level
 * last-write-wins on `updatedAt` (ties go to whichever arrives at the server later, i.e. gets
 * the higher `seq` — see DECISIONS.md); everything the caller hasn't seen yet, including its
 * own just-applied pushes, comes back in `changes`.
 */
async function handleSync(request: Request, env: Env): Promise<Response> {
  const startMs = Date.now();
  const device = await authenticate(request, env);
  if (!device) return json({ error: "unauthorized" }, 401);

  const parsed = await parseSyncRequest(request);
  if (parsed instanceof Response) return parsed;
  const {
    since,
    incoming,
    incomingFavorites,
    favoritesAware,
    incomingShows,
    favoriteShowsAware,
    incomingLikedTracks,
    likedTracksAware,
    incomingExternalSources,
    externalSourcesAware,
    skippedKeys,
  } = parsed;

  const now = Date.now();

  const authHeader = request.headers.get("Authorization");
  const requestToken = authHeader ? authHeader.slice("Bearer ".length).trim() : "";
  const requestTokenHash = await sha256Hex(requestToken);

  const cursor = await env.DB.prepare("SELECT retentionFloorSeq FROM seqs WHERE groupId = ?")
    .bind(device.groupId)
    .first<{ retentionFloorSeq: number }>();
  if (!cursor) throw new Error(`no seq counter for group ${device.groupId}`);

  // `since` is a seq value, not a timestamp — it can only be compared against another seq.
  // retentionFloorSeq rises when the daily purge job removes old tombstones; a device
  // whose cursor sits below it can no longer trust that gap, since a delete it missed might
  // already be gone from this table.
  //
  // since === 0 is a fresh client doing a full resync already — it has no prior gap to
  // distrust, so the floor never applies to it. Without this guard, a brand-new pairing would
  // 410-loop forever the moment the floor ever moves off 0, since 0 is less than anything
  // positive.
  if (since > 0 && since < cursor.retentionFloorSeq) {
    return json({ error: "cursor too old; full resync required" }, 410);
  }

  const responseHeaders = await rotateTokenIfDue(env, device, requestTokenHash, now);

  if (incoming.length > 0) {
    await applyIncomingChanges(env, device, incoming, now);
  }
  if (incomingFavorites.length > 0) {
    await applyIncomingFavoriteArtistChanges(env, device, incomingFavorites, now);
  }

  if (incomingShows.length > 0) {
    await applyIncomingFavoriteShowChanges(env, device, incomingShows, now);
  }
  if (incomingLikedTracks.length > 0) {
    await applyIncomingLikedTrackChanges(env, device, incomingLikedTracks, now);
  }
  if (incomingExternalSources.length > 0) {
    await applyIncomingExternalSourceChanges(env, device, incomingExternalSources, now);
  }

  const {
    progressResults,
    favoriteResults,
    favoriteShowResults,
    likedTrackResults,
    externalSourceResults,
    currentSeq,
  } = await pullChanges(
    env,
    device,
    since,
    favoritesAware,
    favoriteShowsAware,
    likedTracksAware,
    externalSourcesAware,
    cursor.retentionFloorSeq
  );
  console.log(
    "handleSync elapsed: " +
      `${Date.now() - startMs}ms (in: progress=${incoming.length}, favorites=${incomingFavorites.length}, ` +
      `likedTracks=${incomingLikedTracks.length}, externalSources=${incomingExternalSources.length}, ` +
      `out: progress=${progressResults.length}, favorites=${favoriteResults.length}, ` +
      `likedTracks=${likedTrackResults.length}, externalSources=${externalSourceResults.length})`
  );

  return json(
    {
      seq: Math.max(currentSeq, since),
      changes: progressResults.map(toWireRow),
      favoriteArtistChanges: favoriteResults.map(toWireFavoriteRow),
      // Only for aware requests, so older clients never see the new fields.
      ...(favoriteShowsAware ? { favoriteShowChanges: favoriteShowResults.map(toWireFavoriteShowRow) } : {}),
      ...(likedTracksAware ? { likedTrackChanges: likedTrackResults.map(toWireLikedTrackRow) } : {}),
      ...(externalSourcesAware
        ? { externalSourceChanges: externalSourceResults.map(toWireExternalSourceRow) }
        : {}),
      ...(skippedKeys.length > 0 ? { skippedKeys } : {}),
    },
    200,
    responseHeaders
  );
}

/**
 * The pull half of handleSync: rows the caller hasn't seen, plus the cursor to report for them.
 * Must run after the push half so the caller's own writes come back.
 */
async function pullChanges(
  env: Env,
  device: DeviceRow,
  since: number,
  favoritesAware: boolean,
  favoriteShowsAware: boolean,
  likedTracksAware: boolean,
  externalSourcesAware: boolean,
  retentionFloorSeq: number
): Promise<{
  progressResults: ProgressRow[];
  favoriteResults: FavoriteArtistRow[];
  favoriteShowResults: FavoriteShowRow[];
  likedTrackResults: LikedTrackRow[];
  externalSourceResults: ExternalSourceRow[];
  currentSeq: number;
}> {
  const progressRows = await env.DB.prepare(
    "SELECT * FROM progress WHERE groupId = ? AND seq > ? ORDER BY seq ASC"
  )
    .bind(device.groupId, since)
    .all<ProgressRow>();
  // The seq counter is shared with progress, so a client that predates favorites advances its
  // cursor past favorite rows it cannot decode. Never send those clients favorites. Favorites-aware
  // requests always replay from 0 rather than from the cursor: a favorite written while the device
  // was on the old build would otherwise be lost, and so would one whose first replay response was
  // dropped. Clients merge by timestamp/tombstone, so repeats are idempotent and the set is small.
  let favoriteResults: FavoriteArtistRow[] = [];
  if (favoritesAware) {
    const favoriteRows = await env.DB.prepare(
      "SELECT * FROM favorite_artists WHERE groupId = ? ORDER BY seq ASC"
    )
      .bind(device.groupId)
      .all<FavoriteArtistRow>();
    favoriteResults = favoriteRows.results ?? [];
  }

  // Same replay-from-0 rule as artists, for the same reasons (shared seq counter, old builds).
  let favoriteShowResults: FavoriteShowRow[] = [];
  if (favoriteShowsAware) {
    const showRows = await env.DB.prepare(
      "SELECT * FROM favorite_shows WHERE groupId = ? ORDER BY seq ASC"
    )
      .bind(device.groupId)
      .all<FavoriteShowRow>();
    favoriteShowResults = showRows.results ?? [];
  }

  // Same replay-from-0 rule as artists and shows.
  let likedTrackResults: LikedTrackRow[] = [];
  if (likedTracksAware) {
    const likedTrackRows = await env.DB.prepare(
      "SELECT * FROM liked_tracks WHERE groupId = ? ORDER BY seq ASC"
    )
      .bind(device.groupId)
      .all<LikedTrackRow>();
    likedTrackResults = likedTrackRows.results ?? [];
  }

  // Same replay-from-0 rule as artists, shows, and liked tracks.
  let externalSourceResults: ExternalSourceRow[] = [];
  if (externalSourcesAware) {
    const externalSourceRows = await env.DB.prepare(
      "SELECT * FROM external_sources WHERE groupId = ? ORDER BY seq ASC"
    )
      .bind(device.groupId)
      .all<ExternalSourceRow>();
    externalSourceResults = externalSourceRows.results ?? [];
  }

  const progressResults = progressRows.results ?? [];
  // The reported cursor must never be lower than the seq of any row in this same response,
  // or the client stores a cursor that undercounts what it just received and re-pulls those
  // rows on every subsequent sync. Deriving it from `results` (read after `applyIncomingChanges`
  // has bumped the counter) rather than from `cursor` (read before) keeps that true even when
  // another device in the group pushes in between: whatever committed by the time this SELECT
  // runs is reflected in both `results` and the seq computed from it, together.
  //
  // It must also never fall below `retentionFloorSeq`. When old tombstones have been purged,
  // active rows created before the purge still have seq < retentionFloorSeq. A client doing a full
  // resync (since = 0) has now received every surviving row up through retentionFloorSeq; advancing
  // the cursor to at least retentionFloorSeq prevents its follow-up sync (since = returned seq)
  // from tripping the HTTP 410 cursor check in handleSync and permanently trapping the client in an infinite 410
  // resync loop (defeating D126 full-resync recovery).
  const lastProgressSeq =
    progressResults.length > 0 ? progressResults[progressResults.length - 1].seq : since;
  // Favorite artist, show and liked-track rows are deliberately not part of the cursor. They are
  // read after the progress query, so a favorite another device wrote in between (sharing the seq
  // counter with progress written alongside it) would advance the cursor past progress rows this
  // response never saw. Favorites are replayed from 0 on every aware request, so they don't need it.
  const currentSeq = Math.max(lastProgressSeq, retentionFloorSeq);
  return {
    progressResults,
    favoriteResults,
    favoriteShowResults,
    likedTrackResults,
    externalSourceResults,
    currentSeq,
  };
}

function toWireRow(row: ProgressRow): ProgressFields {
  const { groupId: _groupId, seq: _seq, lastWriterDeviceId: _writer, ...fields } = row;
  return {
    ...fields,
    finished: Boolean(fields.finished),
    dismissed: Boolean(fields.dismissed),
  };
}

function toWireFavoriteRow(row: FavoriteArtistRow): FavoriteArtistFields {
  const { groupId: _groupId, seq: _seq, lastWriterDeviceId: _writer, ...fields } = row;
  return fields;
}

function toWireFavoriteShowRow(row: FavoriteShowRow): FavoriteShowFields {
  const { groupId: _groupId, seq: _seq, lastWriterDeviceId: _writer, ...fields } = row;
  return fields;
}

function toWireLikedTrackRow(row: LikedTrackRow): LikedTrackFields {
  const { groupId: _groupId, seq: _seq, lastWriterDeviceId: _writer, ...fields } = row;
  return fields;
}

function toWireExternalSourceRow(row: ExternalSourceRow): ExternalSourceFields {
  const { groupId: _groupId, seq: _seq, lastWriterDeviceId: _writer, ...fields } = row;
  return {
    ...fields,
    saved: Boolean(fields.saved),
  };
}

/**
 * The seq of a row written in the same batch as [reserveSeqs]: the bumped counter minus this
 * row's distance from the end. Binds that distance, then the groupId.
 */
const NEXT_RESERVED_SEQ = "(SELECT next - ? FROM seqs WHERE groupId = ?)";

/**
 * Bumps the group's seq counter. Must be the first statement of the `env.DB.batch()` that writes
 * the rows, never its own round trip (#1160): D1 runs a batch as one transaction, so no pull can
 * land between a seq being reserved and its row existing. When it could, that pull returned a
 * later seq as the cursor and the device never saw the earlier row. If the group has no counter,
 * the subquery is NULL and the batch fails on `seq NOT NULL`.
 */
function reserveSeqs(env: Env, groupId: string, count: number): D1PreparedStatement {
  return env.DB.prepare("UPDATE seqs SET next = next + ? WHERE groupId = ?").bind(count, groupId);
}

export async function applyIncomingChanges(
  env: Env,
  device: DeviceRow,
  incoming: ProgressFields[],
  now: number
): Promise<number> {
  // Normalize before dedup and lookup: a badly clock-skewed device can't permanently pin a
  // row into the future, and the clamped value is what both dedup and LWW compare against.
  // Absent nullable fields are normalized to explicit null here too. Both clients omit
  // null-valued optionals by default rather than sending them — kotlinx.serialization only
  // writes properties differing from their default unless `encodeDefaults` is set, and
  // Swift's synthesized `Codable` uses `encodeIfPresent` for Optionals. D1's `.bind()`
  // rejects `undefined` outright, so an omitted `artUrl`/`deletedAt` threw and the whole push
  // 500'd. Both clients now send explicit nulls, but the server accepting either shape is the
  // actual fix: a client that gets this wrong should not be able to 500 the endpoint.
  const normalized = incoming.map((change) => ({
    ...change,
    updatedAt: change.updatedAt > now + FUTURE_CLOCK_CLAMP_MS ? now : change.updatedAt,
    artUrl: change.artUrl ?? null,
    deletedAt: change.deletedAt ?? null,
  }));

  // A single push can contain the same queueKey twice. D1 applies a `env.DB.batch()` in
  // array order regardless of `updatedAt`, so without this dedup step the last occurrence
  // would always win the row — even if an earlier occurrence in the same push has the newer
  // `updatedAt` — and both would consume a seq slot, permanently orphaning one that the pull
  // query would never return. Keeping the highest `updatedAt` (ties go to whichever occurs
  // later in the array, matching "whichever arrives later wins") means exactly one statement
  // and one seq get allocated per key, and the outcome no longer depends on array order.
  const dedupedByKey = new Map<string, ProgressFields>();
  for (const change of normalized) {
    const existing = dedupedByKey.get(change.queueKey);
    if (!existing || change.updatedAt >= existing.updatedAt) {
      dedupedByKey.set(change.queueKey, change);
    }
  }
  const deduped = [...dedupedByKey.values()];

  // Chunked because D1 allows at most 100 bound parameters per query and this binds one per
  // key plus the groupId. A single `IN (...)` over every incoming key 500'd the whole push
  // the moment a client had 100+ changed rows — which is exactly what a first pair with a
  // long listening history looks like.
  const keys = deduped.map((c) => c.queueKey);
  const existingByKey = new Map<string, number>();
  for (let i = 0; i < keys.length; i += KEY_LOOKUP_CHUNK) {
    const chunk = keys.slice(i, i + KEY_LOOKUP_CHUNK);
    const placeholders = chunk.map(() => "?").join(",");
    const existingRows = await env.DB.prepare(
      `SELECT queueKey, updatedAt FROM progress WHERE groupId = ? AND queueKey IN (${placeholders})`
    )
      .bind(device.groupId, ...chunk)
      .all<{ queueKey: string; updatedAt: number }>();
    for (const r of existingRows.results ?? []) existingByKey.set(r.queueKey, r.updatedAt);
  }

  const accepted = deduped.filter((change) => {
    const existingUpdatedAt = existingByKey.get(change.queueKey);
    // >= rather than >: on an exact tie, whichever push reaches the server wins, since it
    // is — by definition — the one arriving now. That's the seq tie-break in practice.
    return existingUpdatedAt === undefined || change.updatedAt >= existingUpdatedAt;
  });

  if (accepted.length === 0) return 0;

  const statements = accepted.map((change, i) =>
    env.DB.prepare(
      `INSERT INTO progress
         (groupId, queueKey, title, subtitle, artUrl, trackIndex, positionMs, trackTitle,
          updatedAt, finished, dismissed, artist, deletedAt, seq, lastWriterDeviceId)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ${NEXT_RESERVED_SEQ}, ?)
       ON CONFLICT (groupId, queueKey) DO UPDATE SET
         title = excluded.title, subtitle = excluded.subtitle, artUrl = excluded.artUrl,
         trackIndex = excluded.trackIndex, positionMs = excluded.positionMs,
         trackTitle = excluded.trackTitle, updatedAt = excluded.updatedAt,
         finished = excluded.finished, dismissed = excluded.dismissed, artist = excluded.artist,
         deletedAt = excluded.deletedAt, seq = excluded.seq,
         lastWriterDeviceId = excluded.lastWriterDeviceId
       WHERE excluded.updatedAt >= progress.updatedAt`
    ).bind(
      device.groupId,
      change.queueKey,
      change.title,
      change.subtitle,
      change.artUrl,
      change.trackIndex,
      change.positionMs,
      change.trackTitle,
      change.updatedAt,
      change.finished ? 1 : 0,
      change.dismissed ? 1 : 0,
      change.artist,
      change.deletedAt,
      accepted.length - i,
      device.groupId,
      device.id
    )
  );

  await env.DB.batch([reserveSeqs(env, device.groupId, accepted.length), ...statements]);
  return accepted.length;
}

export async function applyIncomingFavoriteArtistChanges(
  env: Env,
  device: DeviceRow,
  incoming: FavoriteArtistFields[],
  now: number
): Promise<number> {
  const normalized = incoming.map((change) => ({
    ...change,
    updatedAt: change.updatedAt > now + FUTURE_CLOCK_CLAMP_MS ? now : change.updatedAt,
    deletedAt: change.deletedAt ?? null,
  }));

  const dedupedByKey = new Map<string, FavoriteArtistFields>();
  for (const change of normalized) {
    const existing = dedupedByKey.get(change.artistKey);
    if (!existing || change.updatedAt >= existing.updatedAt) {
      dedupedByKey.set(change.artistKey, change);
    }
  }
  const deduped = [...dedupedByKey.values()];

  const keys = deduped.map((c) => c.artistKey);
  const existingByKey = new Map<string, number>();
  for (let i = 0; i < keys.length; i += KEY_LOOKUP_CHUNK) {
    const chunk = keys.slice(i, i + KEY_LOOKUP_CHUNK);
    const placeholders = chunk.map(() => "?").join(",");
    const existingRows = await env.DB.prepare(
      `SELECT artistKey, updatedAt FROM favorite_artists WHERE groupId = ? AND artistKey IN (${placeholders})`
    )
      .bind(device.groupId, ...chunk)
      .all<{ artistKey: string; updatedAt: number }>();
    for (const r of existingRows.results ?? []) existingByKey.set(r.artistKey, r.updatedAt);
  }

  const accepted = deduped.filter((change) => {
    const existingUpdatedAt = existingByKey.get(change.artistKey);
    return existingUpdatedAt === undefined || change.updatedAt >= existingUpdatedAt;
  });
  if (accepted.length === 0) return 0;

  const statements = accepted.map((change, i) =>
    env.DB.prepare(
      `INSERT INTO favorite_artists
         (groupId, artistKey, updatedAt, deletedAt, seq, lastWriterDeviceId)
       VALUES (?, ?, ?, ?, ${NEXT_RESERVED_SEQ}, ?)
       ON CONFLICT (groupId, artistKey) DO UPDATE SET
         updatedAt = excluded.updatedAt, deletedAt = excluded.deletedAt, seq = excluded.seq,
         lastWriterDeviceId = excluded.lastWriterDeviceId
       WHERE excluded.updatedAt >= favorite_artists.updatedAt`
    ).bind(device.groupId, change.artistKey, change.updatedAt, change.deletedAt, accepted.length - i, device.groupId, device.id)
  );
  await env.DB.batch([reserveSeqs(env, device.groupId, accepted.length), ...statements]);
  return accepted.length;
}

export async function applyIncomingFavoriteShowChanges(
  env: Env,
  device: DeviceRow,
  incoming: FavoriteShowFields[],
  now: number
): Promise<number> {
  const normalized = incoming.map((change) => ({
    ...change,
    updatedAt: change.updatedAt > now + FUTURE_CLOCK_CLAMP_MS ? now : change.updatedAt,
    deletedAt: change.deletedAt ?? null,
  }));

  const dedupedByKey = new Map<string, FavoriteShowFields>();
  for (const change of normalized) {
    const existing = dedupedByKey.get(change.showKey);
    if (!existing || change.updatedAt >= existing.updatedAt) {
      dedupedByKey.set(change.showKey, change);
    }
  }
  const deduped = [...dedupedByKey.values()];

  const keys = deduped.map((c) => c.showKey);
  const existingByKey = new Map<string, number>();
  for (let i = 0; i < keys.length; i += KEY_LOOKUP_CHUNK) {
    const chunk = keys.slice(i, i + KEY_LOOKUP_CHUNK);
    const placeholders = chunk.map(() => "?").join(",");
    const existingRows = await env.DB.prepare(
      `SELECT showKey, updatedAt FROM favorite_shows WHERE groupId = ? AND showKey IN (${placeholders})`
    )
      .bind(device.groupId, ...chunk)
      .all<{ showKey: string; updatedAt: number }>();
    for (const r of existingRows.results ?? []) existingByKey.set(r.showKey, r.updatedAt);
  }

  const accepted = deduped.filter((change) => {
    const existingUpdatedAt = existingByKey.get(change.showKey);
    return existingUpdatedAt === undefined || change.updatedAt >= existingUpdatedAt;
  });
  if (accepted.length === 0) return 0;

  // The WHERE on the upsert re-checks last-writer-wins at write time: the lookup above is a
  // separate round trip, so a newer write from another device may have landed since.
  const statements = accepted.map((change, i) =>
    env.DB.prepare(
      `INSERT INTO favorite_shows
         (groupId, showKey, artistKey, artistName, date, venue, location, updatedAt, deletedAt, seq,
          lastWriterDeviceId)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ${NEXT_RESERVED_SEQ}, ?)
       ON CONFLICT (groupId, showKey) DO UPDATE SET
         artistKey = excluded.artistKey, artistName = excluded.artistName, date = excluded.date,
         venue = excluded.venue, location = excluded.location,
         updatedAt = excluded.updatedAt, deletedAt = excluded.deletedAt, seq = excluded.seq,
         lastWriterDeviceId = excluded.lastWriterDeviceId
       WHERE excluded.updatedAt >= favorite_shows.updatedAt`
    ).bind(
      device.groupId,
      change.showKey,
      change.artistKey,
      change.artistName,
      change.date,
      change.venue,
      change.location,
      change.updatedAt,
      change.deletedAt,
      accepted.length - i,
      device.groupId,
      device.id
    )
  );
  await env.DB.batch([reserveSeqs(env, device.groupId, accepted.length), ...statements]);
  return accepted.length;
}

export async function applyIncomingLikedTrackChanges(
  env: Env,
  device: DeviceRow,
  incoming: LikedTrackFields[],
  now: number
): Promise<number> {
  const normalized = incoming.map((change) => ({
    ...change,
    updatedAt: change.updatedAt > now + FUTURE_CLOCK_CLAMP_MS ? now : change.updatedAt,
    artistSlug: change.artistSlug ?? null,
    recordingId: change.recordingId ?? null,
    venueName: change.venueName ?? null,
    artUrl: change.artUrl ?? null,
    streamUrl: change.streamUrl ?? null,
    sourceUrl: change.sourceUrl ?? null,
    sourceTitle: change.sourceTitle ?? null,
    deletedAt: change.deletedAt ?? null,
  }));

  const dedupedByKey = new Map<string, LikedTrackFields>();
  for (const change of normalized) {
    const existing = dedupedByKey.get(change.trackKey);
    if (!existing || change.updatedAt >= existing.updatedAt) {
      dedupedByKey.set(change.trackKey, change);
    }
  }
  const deduped = [...dedupedByKey.values()];

  const keys = deduped.map((c) => c.trackKey);
  const existingByKey = new Map<string, number>();
  for (let i = 0; i < keys.length; i += KEY_LOOKUP_CHUNK) {
    const chunk = keys.slice(i, i + KEY_LOOKUP_CHUNK);
    const placeholders = chunk.map(() => "?").join(",");
    const existingRows = await env.DB.prepare(
      `SELECT trackKey, updatedAt FROM liked_tracks WHERE groupId = ? AND trackKey IN (${placeholders})`
    )
      .bind(device.groupId, ...chunk)
      .all<{ trackKey: string; updatedAt: number }>();
    for (const r of existingRows.results ?? []) existingByKey.set(r.trackKey, r.updatedAt);
  }

  const accepted = deduped.filter((change) => {
    const existingUpdatedAt = existingByKey.get(change.trackKey);
    return existingUpdatedAt === undefined || change.updatedAt > existingUpdatedAt;
  });
  if (accepted.length === 0) return 0;

  // The WHERE on the upsert re-checks last-writer-wins at write time: the lookup above is a
  // separate round trip, so a newer write from another device may have landed since.
  const statements = accepted.map((change, i) =>
    env.DB.prepare(
      `INSERT INTO liked_tracks
         (groupId, trackKey, backend, title, showDate, artistName, artistSlug, recordingId,
          venueName, durationMs, artUrl, streamUrl, sourceUrl, sourceTitle, likedAt, updatedAt,
          deletedAt, seq, lastWriterDeviceId)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ${NEXT_RESERVED_SEQ}, ?)
       ON CONFLICT (groupId, trackKey) DO UPDATE SET
         backend = excluded.backend, title = excluded.title, showDate = excluded.showDate,
         artistName = excluded.artistName, artistSlug = excluded.artistSlug,
         recordingId = excluded.recordingId, venueName = excluded.venueName,
         durationMs = excluded.durationMs, artUrl = excluded.artUrl,
         streamUrl = excluded.streamUrl, sourceUrl = excluded.sourceUrl,
         sourceTitle = excluded.sourceTitle, likedAt = excluded.likedAt,
         updatedAt = excluded.updatedAt, deletedAt = excluded.deletedAt, seq = excluded.seq,
         lastWriterDeviceId = excluded.lastWriterDeviceId
       WHERE excluded.updatedAt > liked_tracks.updatedAt`
    ).bind(
      device.groupId,
      change.trackKey,
      change.backend,
      change.title,
      change.showDate,
      change.artistName,
      change.artistSlug,
      change.recordingId,
      change.venueName,
      change.durationMs,
      change.artUrl,
      change.streamUrl,
      change.sourceUrl,
      change.sourceTitle,
      change.likedAt,
      change.updatedAt,
      change.deletedAt,
      accepted.length - i,
      device.groupId,
      device.id
    )
  );
  await env.DB.batch([reserveSeqs(env, device.groupId, accepted.length), ...statements]);
  return accepted.length;
}

export async function applyIncomingExternalSourceChanges(
  env: Env,
  device: DeviceRow,
  incoming: ExternalSourceFields[],
  now: number
): Promise<number> {
  const normalized = incoming.map((change) => ({
    ...change,
    updatedAt: change.updatedAt > now + FUTURE_CLOCK_CLAMP_MS ? now : change.updatedAt,
    deletedAt: change.deletedAt ?? null,
  }));

  const dedupedByKey = new Map<string, ExternalSourceFields>();
  for (const change of normalized) {
    const existing = dedupedByKey.get(change.queueKey);
    if (!existing || change.updatedAt >= existing.updatedAt) {
      dedupedByKey.set(change.queueKey, change);
    }
  }
  const deduped = [...dedupedByKey.values()];

  const keys = deduped.map((c) => c.queueKey);
  const existingByKey = new Map<string, number>();
  for (let i = 0; i < keys.length; i += KEY_LOOKUP_CHUNK) {
    const chunk = keys.slice(i, i + KEY_LOOKUP_CHUNK);
    const placeholders = chunk.map(() => "?").join(",");
    const existingRows = await env.DB.prepare(
      `SELECT queueKey, updatedAt FROM external_sources WHERE groupId = ? AND queueKey IN (${placeholders})`
    )
      .bind(device.groupId, ...chunk)
      .all<{ queueKey: string; updatedAt: number }>();
    for (const r of existingRows.results ?? []) existingByKey.set(r.queueKey, r.updatedAt);
  }

  const accepted = deduped.filter((change) => {
    const existingUpdatedAt = existingByKey.get(change.queueKey);
    return existingUpdatedAt === undefined || change.updatedAt >= existingUpdatedAt;
  });
  if (accepted.length === 0) return 0;

  // The WHERE on the upsert re-checks last-writer-wins at write time: the lookup above is a
  // separate round trip, so a newer write from another device may have landed since.
  const statements = accepted.map((change, i) =>
    env.DB.prepare(
      `INSERT INTO external_sources
         (groupId, queueKey, kind, value, title, saved, addedAt, updatedAt, deletedAt, seq,
          lastWriterDeviceId)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ${NEXT_RESERVED_SEQ}, ?)
       ON CONFLICT (groupId, queueKey) DO UPDATE SET
         kind = excluded.kind, value = excluded.value, title = excluded.title,
         saved = excluded.saved, addedAt = excluded.addedAt, updatedAt = excluded.updatedAt,
         deletedAt = excluded.deletedAt, seq = excluded.seq,
         lastWriterDeviceId = excluded.lastWriterDeviceId
       WHERE excluded.updatedAt >= external_sources.updatedAt`
    ).bind(
      device.groupId,
      change.queueKey,
      change.kind,
      change.value,
      change.title,
      change.saved ? 1 : 0,
      change.addedAt,
      change.updatedAt,
      change.deletedAt,
      accepted.length - i,
      device.groupId,
      device.id
    )
  );
  await env.DB.batch([reserveSeqs(env, device.groupId, accepted.length), ...statements]);
  return accepted.length;
}

// ------------------------------------------------------------------ health

/**
 * Unauthenticated on purpose: the smoke-test gate (issue #249) calls this right after
 * deploying to staging, before any device token exists there. The `SELECT 1` is what makes
 * this worth more than the platform's own health check — a Worker can boot and answer 200
 * with a dead D1 binding, and that's exactly the failure mode a deploy gate exists to catch.
 */
async function handleHealth(env: Env): Promise<Response> {
  await env.DB.prepare("SELECT 1").first();
  return json({ status: "ok" });
}

// -------------------------------------------------------------- retention

/**
 * Raises `retentionFloorSeq` before deleting the tombstones it covers, per group, in one
 * `env.DB.batch()` each — never the other order. A client that read the old floor and is
 * mid-request when the delete alone had already landed could pull a `since` that's now a lie:
 * a gap it can no longer trust exists (D121), but nothing yet told it to distrust it. Raising
 * the floor first means that gap always 410s (D126's `since = 0` exemption still applies to
 * anyone doing a full resync anyway) rather than silently under-syncing.
 *
 * `rowsPurged` (this job's only observability) comes from the DELETE statement's own
 * `meta.changes` rather than a separate `COUNT(*)` taken before the batch runs — a tombstone
 * crossing `cutoff` between the two reads used to be counted (or not) inconsistently with
 * whether it was actually deleted. Reading the count off the delete itself closes that gap:
 * the number reported is, by construction, the number of rows that statement removed.
 */
export async function purgeOldTombstones(
  env: Env,
  now: number
): Promise<{ groupsPurged: number; rowsPurged: number }> {
  const cutoff = now - TOMBSTONE_RETENTION_MS;
  const candidates = await env.DB.prepare(
    `SELECT groupId, MAX(maxSeq) as maxSeq
     FROM (
       SELECT groupId, MAX(seq) as maxSeq
       FROM progress
       WHERE deletedAt IS NOT NULL AND deletedAt < ?
       GROUP BY groupId
       UNION ALL
       SELECT groupId, MAX(seq) as maxSeq
       FROM favorite_artists
       WHERE deletedAt IS NOT NULL AND deletedAt < ?
       GROUP BY groupId
       UNION ALL
       SELECT groupId, MAX(seq) as maxSeq
       FROM favorite_shows
       WHERE deletedAt IS NOT NULL AND deletedAt < ?
       GROUP BY groupId
       UNION ALL
       SELECT groupId, MAX(seq) as maxSeq
       FROM liked_tracks
       WHERE deletedAt IS NOT NULL AND deletedAt < ?
       GROUP BY groupId
       UNION ALL
       SELECT groupId, MAX(seq) as maxSeq
       FROM external_sources
       WHERE deletedAt IS NOT NULL AND deletedAt < ?
       GROUP BY groupId
     )
     GROUP BY groupId`
  )
    .bind(cutoff, cutoff, cutoff, cutoff, cutoff)
    .all<{ groupId: string; maxSeq: number }>();

  const groups = candidates.results ?? [];
  let rowsPurged = 0;

  for (const group of groups) {
    const [
      ,
      deleteProgressResult,
      deleteFavoritesResult,
      deleteShowsResult,
      deleteLikedTracksResult,
      deleteExternalSourcesResult,
    ] = await env.DB.batch([
      env.DB.prepare(
        "UPDATE seqs SET retentionFloorSeq = MAX(retentionFloorSeq, ?) WHERE groupId = ?"
      ).bind(group.maxSeq, group.groupId),
      env.DB.prepare(
        "DELETE FROM progress WHERE groupId = ? AND deletedAt IS NOT NULL AND deletedAt < ?"
      ).bind(group.groupId, cutoff),
      env.DB.prepare(
        "DELETE FROM favorite_artists WHERE groupId = ? AND deletedAt IS NOT NULL AND deletedAt < ?"
      ).bind(group.groupId, cutoff),
      env.DB.prepare(
        "DELETE FROM favorite_shows WHERE groupId = ? AND deletedAt IS NOT NULL AND deletedAt < ?"
      ).bind(group.groupId, cutoff),
      env.DB.prepare(
        "DELETE FROM liked_tracks WHERE groupId = ? AND deletedAt IS NOT NULL AND deletedAt < ?"
      ).bind(group.groupId, cutoff),
      env.DB.prepare(
        "DELETE FROM external_sources WHERE groupId = ? AND deletedAt IS NOT NULL AND deletedAt < ?"
      ).bind(group.groupId, cutoff),
    ]);
    rowsPurged +=
      deleteProgressResult.meta.changes +
      deleteFavoritesResult.meta.changes +
      deleteShowsResult.meta.changes +
      deleteLikedTracksResult.meta.changes +
      deleteExternalSourcesResult.meta.changes;
  }

  return { groupsPurged: groups.length, rowsPurged };
}

// -------------------------------------------------------------- devices

async function handleDevicesList(request: Request, env: Env): Promise<Response> {
  const device = await authenticate(request, env);
  if (!device) return json({ error: "unauthorized" }, 401);

  const rows = await env.DB.prepare(
    "SELECT id, name, platform, createdAt, lastSeenAt FROM devices WHERE groupId = ? AND revokedAt IS NULL"
  )
    .bind(device.groupId)
    .all<Pick<DeviceRow, "id" | "name" | "platform" | "createdAt" | "lastSeenAt">>();

  return json({
    devices: (rows.results ?? []).map((r) => ({
      deviceId: r.id,
      name: r.name,
      platform: r.platform,
      createdAt: r.createdAt,
      lastSeenAt: r.lastSeenAt,
      isSelf: r.id === device.id,
    })),
  });
}

/** Any paired device can revoke any other in its own group — the lost-device recovery path. */
async function handleDeviceRevoke(request: Request, env: Env, targetId: string): Promise<Response> {
  const device = await authenticate(request, env);
  if (!device) return json({ error: "unauthorized" }, 401);

  const target = await env.DB.prepare("SELECT groupId FROM devices WHERE id = ?")
    .bind(targetId)
    .first<{ groupId: string }>();
  if (!target) return json({ error: "no such device" }, 404);
  if (target.groupId !== device.groupId) return json({ error: "not in your group" }, 403);

  await env.DB.prepare("UPDATE devices SET revokedAt = ? WHERE id = ?")
    .bind(Date.now(), targetId)
    .run();

  return json({ revoked: true });
}

// ------------------------------------------------------------------ router

// ------------------------------------------------------------- feedback

/**
 * In-app bug reports. The browser route (GitHub's new-issue page) needs the reporter to hold a
 * GitHub account that may post on an outside repo, which managed/EMU accounts can't (#902), so
 * the Worker files the issue itself with a repo-scoped token held only as a Worker secret.
 */
const FEEDBACK_REPO = "mkny13/couch-tour";
const MAX_FEEDBACK_BODY_BYTES = 64 * 1024;
const MAX_FEEDBACK_TITLE_CHARS = 200;
const MAX_FEEDBACK_DESCRIPTION_CHARS = 8000;
const MAX_FEEDBACK_FIELD_CHARS = 256;
const MAX_FEEDBACK_SUMMARY_CHARS = 2000;
const MAX_FEEDBACK_TAIL_CHARS = 30000;

/** Optional string field: absent -> fallback, wrong type or too long -> ValidationError. */
function optText(value: unknown, field: string, max: number, fallback = "Unknown"): string {
  if (value === undefined || value === null || value === "") return fallback;
  return text(value, field, max);
}

async function handleFeedback(request: Request, env: Env): Promise<Response> {
  if (!env.GITHUB_TOKEN) return json({ error: "feedback is not configured" }, 503);

  // Sync auth is optional: a device that has it is limited per device id, everyone else per IP.
  const caller = await authenticate(request, env);
  const key = caller
    ? `feedback:dev:${caller.id}`
    : `feedback:ip:${request.headers.get("CF-Connecting-IP") ?? "unknown"}`;
  const { success } = await env.FEEDBACK_LIMITER.limit({ key });
  if (!success) return json({ error: "too many reports; try again in a minute" }, 429);

  let body: Record<string, unknown> | null;
  try {
    body = await readJson<Record<string, unknown>>(request, MAX_FEEDBACK_BODY_BYTES);
  } catch (e) {
    if (e instanceof BodyTooLargeError) return tooLarge(`request body exceeds ${MAX_FEEDBACK_BODY_BYTES} bytes`);
    throw e;
  }
  if (!body || typeof body !== "object") return badRequest("invalid JSON body");

  let issueTitle: string, description: string;
  let platform: string, appVersion: string, device: string, osVersion: string, screen: string, channel: string;
  let summary: string, tail: string;
  try {
    issueTitle = text(body.title, "title", MAX_FEEDBACK_TITLE_CHARS).trim();
    description = text(body.description, "description", MAX_FEEDBACK_DESCRIPTION_CHARS).trim();
    platform = optText(body.platform, "platform", MAX_FEEDBACK_FIELD_CHARS);
    appVersion = optText(body.appVersion, "appVersion", MAX_FEEDBACK_FIELD_CHARS);
    device = optText(body.device, "device", MAX_FEEDBACK_FIELD_CHARS);
    osVersion = optText(body.osVersion, "osVersion", MAX_FEEDBACK_FIELD_CHARS);
    screen = optText(body.screen, "screen", MAX_FEEDBACK_FIELD_CHARS);
    channel = optText(body.channel, "channel", MAX_FEEDBACK_FIELD_CHARS, "");
    summary = optText(body.diagnosticsSummary, "diagnosticsSummary", MAX_FEEDBACK_SUMMARY_CHARS, "");
    tail = optText(body.diagnosticsTail, "diagnosticsTail", MAX_FEEDBACK_TAIL_CHARS, "");
  } catch (e) {
    if (e instanceof ValidationError) return badRequest(e.message);
    throw e;
  }
  if (!issueTitle || !description) return badRequest("title and description are required");

  // Mirrors .github/ISSUE_TEMPLATE/bug_report.md. Never `mahler` here: anyone can write this
  // text, and it must not feed the autonomous build queue. Reports from the owner's own sync
  // group get `in-app:owner` instead; the expand-in-app-report workflow rewrites those into a
  // full issue and then adds `mahler` (D373, #967).
  const fence = "```";
  const lines = [
    "**Describe the bug**",
    description,
    "",
    "**Environment**",
    `- Platform: ${platform}`,
    `- App version: ${appVersion}`,
    `- Device / model: ${device}`,
    `- OS version: ${osVersion}`,
  ];
  if (channel) lines.push(`- Channel: ${channel}`);
  lines.push("", "**Additional context**", `Screen: ${screen}. Filed from the in-app bug report form.`);
  if (summary) lines.push("", "## Diagnostics", summary);
  // A fence inside the log would end the block early, so it is defanged.
  if (tail) lines.push("", "## Log", fence, tail.replaceAll(fence, "'''"), fence);
  lines.push(
    "",
    "**Escape cause**",
    "<!-- Filled in by whoever fixes it: why did this reach a beta/prod build? -->",
    "",
    "**Check that now catches it**",
    "<!-- A test, CI step, lint or smoke journey that fails if this regresses, or why none is feasible. -->"
  );

  const ownerGroups = (env.FEEDBACK_OWNER_GROUPS ?? "").split(",").map((g) => g.trim()).filter(Boolean);
  const labels = caller && ownerGroups.includes(caller.groupId) ? ["type:bug", "in-app:owner"] : ["type:bug"];

  const gh = await fetch(`https://api.github.com/repos/${FEEDBACK_REPO}/issues`, {
    method: "POST",
    headers: {
      Authorization: `Bearer ${env.GITHUB_TOKEN}`,
      Accept: "application/vnd.github+json",
      "X-GitHub-Api-Version": "2022-11-28",
      "User-Agent": "couch-tour-sync",
      "content-type": "application/json",
    },
    body: JSON.stringify({ title: issueTitle, body: lines.join("\n"), labels }),
  });
  if (!gh.ok) {
    console.error(`GitHub issue create failed: ${gh.status}`);
    return json({ error: "could not file the report" }, 502);
  }
  const created = (await gh.json()) as { number?: unknown; html_url?: unknown };
  if (typeof created.number !== "number" || typeof created.html_url !== "string") {
    return json({ error: "could not file the report" }, 502);
  }
  return json({ number: created.number, url: created.html_url });
}

async function route(request: Request, env: Env): Promise<Response> {
  const url = new URL(request.url);
  const { pathname } = url;
  const { method } = request;

  if (method === "GET" && pathname === "/health") return handleHealth(env);
  if (method === "POST" && pathname === "/pair/start") return handlePairStart(request, env);
  if (method === "POST" && pathname === "/pair/claim") return handlePairClaim(request, env);
  if (method === "POST" && pathname === "/sync") return handleSync(request, env);
  if (method === "POST" && pathname === "/feedback") return handleFeedback(request, env);
  if (method === "GET" && pathname === "/devices") return handleDevicesList(request, env);

  const deviceMatch = pathname.match(/^\/devices\/([^/]+)$/);
  if (method === "DELETE" && deviceMatch) {
    return handleDeviceRevoke(request, env, decodeURIComponent(deviceMatch[1]));
  }

  return json({ error: "not found" }, 404);
}

export default {
  /**
   * No CORS headers anywhere, deliberately: both clients are native (OkHttp on Android,
   * URLSession on macOS) and no browser ever calls this. Omitting `Access-Control-Allow-Origin`
   * means a page on any origin can still *send* a request but cannot read the response, which
   * is the correct default for an API whose entire auth model is a bearer token. Adding
   * permissive CORS "just in case" would be a strict downgrade — see D149.
   *
   * The catch is what keeps internals off the wire. An uncaught throw leaves the response to
   * the platform: `wrangler dev` returns the exception with a full stack trace and the
   * developer's absolute filesystem paths, and production returns Cloudflare's generic 1101
   * page. Neither is ours to rely on, and the `no seq counter for group ${groupId}` throw
   * below would have been the thing leaking. Details go to the log; the client gets a bare 500.
   */
  async fetch(request: Request, env: Env): Promise<Response> {
    try {
      return await route(request, env);
    } catch (e) {
      console.error("Unhandled error", e);
      return json({ error: "internal error" }, 500);
    }
  },

  /**
   * Cloudflare Cron Trigger entry point (`wrangler.toml`'s `[triggers]`) — the 180-day
   * tombstone purge flagged since D121/D126 and never wired to anything until now. `waitUntil`
   * so the platform doesn't tear down the Worker mid-purge the moment this returns.
   */
  async scheduled(_controller: ScheduledController, env: Env, ctx: ExecutionContext): Promise<void> {
    ctx.waitUntil(
      purgeOldTombstones(env, Date.now()).then((stats) => {
        console.log(`Tombstone purge: ${stats.rowsPurged} row(s) across ${stats.groupsPurged} group(s)`);
      })
    );
  },
} satisfies ExportedHandler<Env>;
