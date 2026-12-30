import { env, createExecutionContext, waitOnExecutionContext } from "cloudflare:test";
import { beforeEach, describe, expect, test } from "vitest";
import worker, {
  applyIncomingTableChanges,
  purgeOldTombstones,
  SYNC_TABLES,
} from "../src/index";
import { sha256Hex } from "../src/crypto";
import type { DeviceRow } from "../src/types";
import schemaSql from "../schema.sql?raw";
import syncContractFixture from "../../app/src/test/resources/fixtures/sync_contract_v1.json";

// Tables in child-before-parent order, so DROP TABLE never trips a foreign key still
// pointing at a not-yet-dropped table.
const TABLES = [
  "external_sources",
  "liked_tracks",
  "favorite_shows",
  "favorite_artists",
  "progress",
  "pairings",
  "devices",
  "seqs",
  "groups",
];

/**
 * `D1Database.exec()` treats each newline as a separate statement rather than parsing
 * semicolons, so every statement is flattened onto one line before being split on `;`.
 */
async function applySchema(): Promise<void> {
  const statements = schemaSql
    .split("\n")
    .filter((line) => !line.trim().startsWith("--"))
    .join(" ")
    .split(";")
    .map((s) => s.trim())
    .filter(Boolean);
  for (const statement of statements) {
    await env.DB.exec(statement);
  }
}

// The pool doesn't isolate D1 storage between tests in the same file, so each test starts
// from a known-empty schema by dropping and recreating it explicitly.
beforeEach(async () => {
  for (const table of TABLES) {
    await env.DB.exec(`DROP TABLE IF EXISTS ${table}`);
  }
  await applySchema();
});

async function call(request: Request): Promise<Response> {
  const ctx = createExecutionContext();
  const response = await worker.fetch(request, env, ctx);
  await waitOnExecutionContext(ctx);
  return response;
}

function req(path: string, init: RequestInit = {}): Request {
  return new Request(`https://sync.test${path}`, {
    headers: { "content-type": "application/json", ...(init.headers ?? {}) },
    ...init,
  });
}

async function pairStart(deviceName = "device-a", platform = "test") {
  const response = await call(
    req("/pair/start", {
      method: "POST",
      // A unique per-call IP so PAIR_START_LIMITER's per-IP bucket never accumulates across
      // tests: D1 storage (and this rate limiter) isn't isolated between tests in this file,
      // and every test here pairs at least one fresh group.
      headers: { "CF-Connecting-IP": crypto.randomUUID() },
      body: JSON.stringify({ deviceName, platform }),
    })
  );
  expect(response.status).toBe(200);
  return (await response.json()) as {
    code: string;
    expiresAt: number;
    deviceId: string;
    deviceToken: string;
  };
}

async function pairClaim(code: string, deviceName = "device-b", platform = "test") {
  const response = await call(
    req("/pair/claim", { method: "POST", body: JSON.stringify({ code, deviceName, platform }) })
  );
  expect(response.status).toBe(200);
  return (await response.json()) as { deviceId: string; deviceToken: string };
}

/** Pairs two devices in a fresh group and returns their bearer tokens. */
async function pairTwoDevices() {
  const a = await pairStart();
  const b = await pairClaim(a.code);
  return { tokenA: a.deviceToken, tokenB: b.deviceToken };
}

async function deviceRowForToken(token: string): Promise<DeviceRow> {
  const hash = await sha256Hex(token);
  const row = await env.DB.prepare("SELECT * FROM devices WHERE tokenHash = ?")
    .bind(hash)
    .first<DeviceRow>();
  if (!row) throw new Error("device not found for token");
  return row;
}

function change(overrides: Partial<Record<string, unknown>> = {}): Record<string, unknown> {
  return {
    queueKey: "show-1|track-1",
    title: "Track One",
    subtitle: "Show One",
    artUrl: null,
    trackIndex: 0,
    positionMs: 1000,
    trackTitle: "Track One",
    updatedAt: Date.now(),
    finished: false,
    dismissed: false,
    artist: "Phish",
    deletedAt: null,
    ...overrides,
  };
}

function favoriteChange(overrides: Partial<Record<string, unknown>> = {}): Record<string, unknown> {
  return {
    artistKey: "phish",
    updatedAt: Date.now(),
    deletedAt: null,
    ...overrides,
  };
}

async function sync(
  token: string,
  since: number,
  changes: Record<string, unknown>[],
  favoriteArtistChanges: Record<string, unknown>[] = []
) {
  return call(
    req("/sync", {
      method: "POST",
      headers: { authorization: `Bearer ${token}` },
      body: JSON.stringify({ since, changes, favoriteArtistChanges }),
    })
  );
}

async function legacySync(token: string, since: number) {
  // Pre-favorites clients never send favoriteArtistChanges.
  return call(
    req("/sync", {
      method: "POST",
      headers: { authorization: `Bearer ${token}` },
      body: JSON.stringify({ since, changes: [] }),
    })
  );
}

describe("staggered upgrade", () => {
  test("a favorite synced while a device is on an old client still reaches it after it upgrades", async () => {
    const { tokenA, tokenB } = await pairTwoDevices();
    await sync(tokenA, 0, [], [favoriteChange({ artistKey: "phish", updatedAt: 1000 })]);
    await sync(tokenA, 0, [change()]);

    // B is still on the old build: no favorites are sent, and its cursor moves past the favorite.
    const legacy = await legacySync(tokenB, 0);
    const legacyBody = (await legacy.json()) as { seq: number; favoriteArtistChanges: unknown[] };
    expect(legacyBody.favoriteArtistChanges).toEqual([]);

    // B upgrades and syncs from its saved cursor; the favorite must still arrive.
    const upgraded = await sync(tokenB, legacyBody.seq, []);
    const upgradedBody = (await upgraded.json()) as {
      seq: number;
      favoriteArtistChanges: { artistKey: string }[];
    };
    expect(upgradedBody.favoriteArtistChanges.map((f) => f.artistKey)).toEqual(["phish"]);

    // Replay is unconditional, so a later sync resends it (idempotent on the client).
    const again = await sync(tokenB, upgradedBody.seq, []);
    const againBody = (await again.json()) as { favoriteArtistChanges: { artistKey: string }[] };
    expect(againBody.favoriteArtistChanges.map((f) => f.artistKey)).toEqual(["phish"]);
  });

  test("a dropped first favorites-aware response is replayed on retry", async () => {
    const { tokenA, tokenB } = await pairTwoDevices();
    await sync(tokenA, 0, [], [favoriteChange({ artistKey: "phish", updatedAt: 1000 })]);
    await sync(tokenA, 0, [change()]);

    const legacy = await legacySync(tokenB, 0);
    const { seq } = (await legacy.json()) as { seq: number };

    // First favorites-aware request: response is discarded (network drop).
    await sync(tokenB, seq, []);

    // Identical retry with the same cursor must still carry the favorite.
    const retry = await sync(tokenB, seq, []);
    const retryBody = (await retry.json()) as { favoriteArtistChanges: { artistKey: string }[] };
    expect(retryBody.favoriteArtistChanges.map((f) => f.artistKey)).toEqual(["phish"]);
  });
});

describe("happy paths", () => {
  test("health check", async () => {
    const response = await call(req("/health"));
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ status: "ok" });
  });

  test("pair -> claim -> sync round trip: a push from one device is pulled by the other", async () => {
    const { tokenA, tokenB } = await pairTwoDevices();

    const pushResponse = await sync(tokenA, 0, [change()]);
    expect(pushResponse.status).toBe(200);
    const pushBody = (await pushResponse.json()) as { seq: number; changes: unknown[] };
    expect(pushBody.changes).toHaveLength(1);

    const pullResponse = await sync(tokenB, 0, []);
    expect(pullResponse.status).toBe(200);
    const pullBody = (await pullResponse.json()) as { seq: number; changes: { queueKey: string }[] };
    expect(pullBody.changes).toHaveLength(1);
    expect(pullBody.changes[0].queueKey).toBe("show-1|track-1");
    expect(pullBody.seq).toBe(pushBody.seq);
  });

  test("favorite artists push/pull with tombstones", async () => {
    const { tokenA, tokenB } = await pairTwoDevices();
    const pushResponse = await sync(tokenA, 0, [], [favoriteChange({ artistKey: "phish", updatedAt: 1000 })]);
    expect(pushResponse.status).toBe(200);
    const pushBody = (await pushResponse.json()) as {
      seq: number;
      favoriteArtistChanges: { artistKey: string; deletedAt: number | null }[];
    };
    expect(pushBody.favoriteArtistChanges).toHaveLength(1);
    expect(pushBody.favoriteArtistChanges[0].artistKey).toBe("phish");
    expect(pushBody.favoriteArtistChanges[0].deletedAt).toBeNull();

    const pullResponse = await sync(tokenB, 0, [], []);
    expect(pullResponse.status).toBe(200);
    const pullBody = (await pullResponse.json()) as {
      seq: number;
      favoriteArtistChanges: { artistKey: string; deletedAt: number | null }[];
    };
    expect(pullBody.favoriteArtistChanges).toHaveLength(1);
    expect(pullBody.favoriteArtistChanges[0]).toMatchObject({ artistKey: "phish", deletedAt: null });

    const tombstoneResponse = await sync(
      tokenA,
      pullBody.seq,
      [],
      [favoriteChange({ artistKey: "phish", updatedAt: 2000, deletedAt: 2000 })]
    );
    expect(tombstoneResponse.status).toBe(200);
    const tombstoneBody = (await tombstoneResponse.json()) as {
      favoriteArtistChanges: { artistKey: string; deletedAt: number | null }[];
    };
    expect(tombstoneBody.favoriteArtistChanges).toHaveLength(1);
    expect(tombstoneBody.favoriteArtistChanges[0]).toMatchObject({ artistKey: "phish", deletedAt: 2000 });
  });

  test("youtube:<channelId> favorite artist push/pull round-trip with tombstone", async () => {
    const { tokenA, tokenB } = await pairTwoDevices();
    const channelKey = "youtube:UCDEPOd0RCvw8iSTqFpSBZLA";

    const pushResponse = await sync(tokenA, 0, [], [favoriteChange({ artistKey: channelKey, updatedAt: 1000 })]);
    expect(pushResponse.status).toBe(200);

    const pullResponse = await sync(tokenB, 0, [], []);
    expect(pullResponse.status).toBe(200);
    const pullBody = (await pullResponse.json()) as {
      seq: number;
      favoriteArtistChanges: { artistKey: string; deletedAt: number | null }[];
    };
    expect(pullBody.favoriteArtistChanges).toHaveLength(1);
    expect(pullBody.favoriteArtistChanges[0]).toMatchObject({ artistKey: channelKey, deletedAt: null });

    const tombstonePush = await sync(
      tokenA,
      pullBody.seq,
      [],
      [favoriteChange({ artistKey: channelKey, updatedAt: 2000, deletedAt: 2000 })]
    );
    expect(tombstonePush.status).toBe(200);

    const tombstonePull = await sync(tokenB, pullBody.seq, [], []);
    expect(tombstonePull.status).toBe(200);
    const tombstoneBody = (await tombstonePull.json()) as {
      favoriteArtistChanges: { artistKey: string; deletedAt: number | null }[];
    };
    expect(tombstoneBody.favoriteArtistChanges).toHaveLength(1);
    expect(tombstoneBody.favoriteArtistChanges[0]).toMatchObject({ artistKey: channelKey, deletedAt: 2000 });
  });

  test("returns 410 when since is below the retention floor, but since = 0 is exempt", async () => {
    const { tokenA } = await pairTwoDevices();
    const device = await deviceRowForToken(tokenA);
    await env.DB.prepare("UPDATE seqs SET retentionFloorSeq = ? WHERE groupId = ?")
      .bind(10, device.groupId)
      .run();

    const stale = await sync(tokenA, 5, []);
    expect(stale.status).toBe(410);
    expect(((await stale.json()) as { error: string }).error).toContain("full resync required");

    const fresh = await sync(tokenA, 0, []);
    expect(fresh.status).toBe(200);
    expect(((await fresh.json()) as { seq: number }).seq).toBe(10);
  });

  test("full resync (since = 0) with active rows below retentionFloorSeq advances cursor to at least retentionFloorSeq", async () => {
    const { tokenA } = await pairTwoDevices();
    const device = await deviceRowForToken(tokenA);

    // Active row created before the purge raised retentionFloorSeq
    await env.DB.prepare(
      `INSERT INTO progress
         (groupId, queueKey, title, subtitle, artUrl, trackIndex, positionMs, trackTitle,
          updatedAt, finished, dismissed, artist, deletedAt, seq, lastWriterDeviceId)
       VALUES (?, 'active-1', 't', 's', NULL, 0, 0, 't', ?, 0, 0, 'a', NULL, 1, ?)`
    )
      .bind(device.groupId, Date.now(), device.id)
      .run();

    // Retention floor is raised to 5 (e.g. by purgeOldTombstones)
    await env.DB.prepare("UPDATE seqs SET next = 6, retentionFloorSeq = 5 WHERE groupId = ?")
      .bind(device.groupId)
      .run();

    // Client performs a full resync with since = 0
    const resync = await sync(tokenA, 0, []);
    expect(resync.status).toBe(200);
    const body = (await resync.json()) as { seq: number; changes: { queueKey: string }[] };
    expect(body.changes).toHaveLength(1);
    expect(body.changes[0].queueKey).toBe("active-1");
    // Returned seq must be bounded by retentionFloorSeq (5), not the active row's seq (1)
    expect(body.seq).toBe(5);

    // Follow-up sync with the returned seq must succeed (200), not trigger a 410 resync loop
    const followUp = await sync(tokenA, body.seq, []);
    expect(followUp.status).toBe(200);
    const followUpBody = (await followUp.json()) as { changes: unknown[] };
    expect(followUpBody.changes).toHaveLength(0);
  });

  test("full resync (since = 0) with empty table under non-zero retentionFloorSeq advances cursor to retentionFloorSeq", async () => {
    const { tokenA } = await pairTwoDevices();
    const device = await deviceRowForToken(tokenA);

    await env.DB.prepare("UPDATE seqs SET next = 6, retentionFloorSeq = 5 WHERE groupId = ?")
      .bind(device.groupId)
      .run();

    const resync = await sync(tokenA, 0, []);
    expect(resync.status).toBe(200);
    const body = (await resync.json()) as { seq: number; changes: unknown[] };
    expect(body.changes).toHaveLength(0);
    expect(body.seq).toBe(5);

    const followUp = await sync(tokenA, body.seq, []);
    expect(followUp.status).toBe(200);
    const followUpBody = (await followUp.json()) as { changes: unknown[] };
    expect(followUpBody.changes).toHaveLength(0);
  });
});

describe("finished/dismissed flag sync", () => {
  test("finished flag pushed by device A is pulled by device B", async () => {
    const { tokenA, tokenB } = await pairTwoDevices();

    // Device A pushes initial progress row
    const push1 = await sync(tokenA, 0, [change({ updatedAt: 1000 })]);
    expect(push1.status).toBe(200);
    const push1Body = (await push1.json()) as { seq: number };

    // Device B pulls and receives the row
    const pull1 = await sync(tokenB, 0, []);
    expect(pull1.status).toBe(200);
    const pull1Body = (await pull1.json()) as { seq: number; changes: { finished: boolean }[] };
    expect(pull1Body.changes).toHaveLength(1);
    expect(pull1Body.changes[0].finished).toBe(false);

    // Device A updates the row with finished: true and a newer updatedAt
    const push2 = await sync(tokenA, push1Body.seq, [change({ finished: true, updatedAt: 2000 })]);
    expect(push2.status).toBe(200);
    const push2Body = (await push2.json()) as { seq: number };

    // Device B pulls and receives the updated row with finished: true
    const pull2 = await sync(tokenB, pull1Body.seq, []);
    expect(pull2.status).toBe(200);
    const pull2Body = (await pull2.json()) as { seq: number; changes: { finished: boolean }[] };
    expect(pull2Body.changes).toHaveLength(1);
    expect(pull2Body.changes[0].finished).toBe(true);
    expect(pull2Body.seq).toBe(push2Body.seq);
  });

  test("dismissed flag pushed by device A is pulled by device B", async () => {
    const { tokenA, tokenB } = await pairTwoDevices();

    // Device A pushes initial progress row
    const push1 = await sync(tokenA, 0, [change({ updatedAt: 1000 })]);
    expect(push1.status).toBe(200);
    const push1Body = (await push1.json()) as { seq: number };

    // Device B pulls and receives the row
    const pull1 = await sync(tokenB, 0, []);
    expect(pull1.status).toBe(200);
    const pull1Body = (await pull1.json()) as { seq: number; changes: { dismissed: boolean }[] };
    expect(pull1Body.changes).toHaveLength(1);
    expect(pull1Body.changes[0].dismissed).toBe(false);

    // Device A updates the row with dismissed: true and a newer updatedAt
    const push2 = await sync(tokenA, push1Body.seq, [change({ dismissed: true, updatedAt: 2000 })]);
    expect(push2.status).toBe(200);
    const push2Body = (await push2.json()) as { seq: number };

    // Device B pulls and receives the updated row with dismissed: true
    const pull2 = await sync(tokenB, pull1Body.seq, []);
    expect(pull2.status).toBe(200);
    const pull2Body = (await pull2.json()) as { seq: number; changes: { dismissed: boolean }[] };
    expect(pull2Body.changes).toHaveLength(1);
    expect(pull2Body.changes[0].dismissed).toBe(true);
    expect(pull2Body.seq).toBe(push2Body.seq);
  });
});

describe("F1: duplicate queueKey within one push", () => {
  test("keeps the entry with the newest updatedAt and allocates exactly one seq", async () => {
    const { tokenA } = await pairTwoDevices();
    const device = await deviceRowForToken(tokenA);
    // Newer listed first: a naive array-order merge (last statement in the D1 batch wins)
    // would let the older entry clobber it. Only updatedAt should decide the outcome.
    const newer = change({ queueKey: "dup-key", trackTitle: "Newer", updatedAt: 2000 });
    const older = change({ queueKey: "dup-key", trackTitle: "Older", updatedAt: 1000 });

    const response = await sync(tokenA, 0, [newer, older]);
    expect(response.status).toBe(200);
    const body = (await response.json()) as { changes: { trackTitle: string; updatedAt: number }[] };
    expect(body.changes).toHaveLength(1);
    expect(body.changes[0].trackTitle).toBe("Newer");
    expect(body.changes[0].updatedAt).toBe(2000);

    // A fresh group's seqs.next starts at 1; exactly one accepted change should bump it to 2.
    // If both duplicates had been accepted (the bug), it would be 3, and the surviving row
    // would carry the lower of the two allocated seqs, orphaning the other slot.
    const seqs = await env.DB.prepare("SELECT next FROM seqs WHERE groupId = ?")
      .bind(device.groupId)
      .first<{ next: number }>();
    expect(seqs!.next).toBe(2);
  });

  test("on an exact updatedAt tie, keeps the later occurrence in the array", async () => {
    const { tokenA } = await pairTwoDevices();
    const first = change({ queueKey: "dup-key", trackTitle: "First", updatedAt: 5000 });
    const second = change({ queueKey: "dup-key", trackTitle: "Second", updatedAt: 5000 });

    const response = await sync(tokenA, 0, [first, second]);
    expect(response.status).toBe(200);
    const body = (await response.json()) as { changes: { trackTitle: string }[] };
    expect(body.changes).toHaveLength(1);
    expect(body.changes[0].trackTitle).toBe("Second");
  });
});

describe("F2: cursor arithmetic under a concurrent push", () => {
  test("the returned seq is never lower than a row it returns, even when another device's push lands mid-request", async () => {
    const { tokenA, tokenB } = await pairTwoDevices();

    // Delay device A's final "what's changed" SELECT until device B's push has fully
    // committed — reproducing "another device pushes between the read and the bump"
    // deterministically, rather than hoping two Promise.all'd requests happen to interleave
    // at the right point. `env` here is the exact object `worker.fetch` receives (this suite
    // calls the worker directly rather than through a wrapped `SELF`), so patching it is
    // visible to the in-flight request.
    const originalPrepare = env.DB.prepare.bind(env.DB);
    let intercepted = false;
    let releaseGate: () => void;
    const gate = new Promise<void>((resolve) => {
      releaseGate = resolve;
    });
    env.DB.prepare = ((sql: string) => {
      const stmt = originalPrepare(sql);
      if (!intercepted && sql.startsWith("SELECT * FROM progress WHERE groupId")) {
        intercepted = true;
        // The real code calls `.bind(...)` before `.all()`, and `.bind()` returns a distinct
        // statement object — patching `stmt.all` directly would be shadowed by the bound
        // statement's own (unpatched) `.all`. Patch the statement `.bind()` returns instead.
        const originalBind = stmt.bind.bind(stmt);
        // eslint-disable-next-line @typescript-eslint/no-explicit-any
        (stmt as any).bind = (...bindArgs: unknown[]) => {
          const bound = originalBind(...bindArgs);
          const originalAll = bound.all.bind(bound);
          // eslint-disable-next-line @typescript-eslint/no-explicit-any
          (bound as any).all = async (...args: unknown[]) => {
            await gate;
            // eslint-disable-next-line @typescript-eslint/no-explicit-any
            return (originalAll as any)(...args);
          };
          return bound;
        };
      }
      return stmt;
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
    }) as any;

    try {
      const aPromise = sync(tokenA, 0, []);

      // Device B's push runs and fully commits — bumping the seq counter and inserting its
      // row — while device A's request is parked at the gate above.
      const bResponse = await sync(tokenB, 0, [change({ queueKey: "b-key" })]);
      expect(bResponse.status).toBe(200);

      releaseGate!();
      const aResponse = await aPromise;
      expect(aResponse.status).toBe(200);
      const aBody = (await aResponse.json()) as { seq: number; changes: { queueKey: string }[] };

      expect(aBody.changes).toHaveLength(1);
      expect(aBody.changes[0].queueKey).toBe("b-key");

      const trueRow = await env.DB.prepare("SELECT seq FROM progress WHERE queueKey = ?")
        .bind("b-key")
        .first<{ seq: number }>();
      expect(aBody.seq).toBeGreaterThanOrEqual(trueRow!.seq);

      // A follow-up sync with the returned cursor must not re-pull the same row.
      const followUp = await sync(tokenA, aBody.seq, []);
      const followUpBody = (await followUp.json()) as { changes: unknown[] };
      expect(followUpBody.changes).toHaveLength(0);
    } finally {
      // Also release the gate so a failed assertion above can't leave request A parked.
      releaseGate!();
      env.DB.prepare = originalPrepare;
    }
  });
});

describe("F3: invalid numeric fields are skipped", () => {
  test("negative trackIndex is skipped with key in skippedKeys", async () => {
    const { tokenA } = await pairTwoDevices();
    const row = change({ trackIndex: -1 });
    const response = await sync(tokenA, 0, [row]);
    expect(response.status).toBe(200);
    const body = (await response.json()) as { changes: unknown[]; skippedKeys?: string[] };
    expect(body.changes).toEqual([]);
    expect(body.skippedKeys).toEqual([row.queueKey]);
  });

  test("negative positionMs is skipped with key in skippedKeys", async () => {
    const { tokenA } = await pairTwoDevices();
    const row = change({ positionMs: -1 });
    const response = await sync(tokenA, 0, [row]);
    expect(response.status).toBe(200);
    const body = (await response.json()) as { changes: unknown[]; skippedKeys?: string[] };
    expect(body.changes).toEqual([]);
    expect(body.skippedKeys).toEqual([row.queueKey]);
  });

  test("negative deletedAt is skipped with key in skippedKeys", async () => {
    const { tokenA } = await pairTwoDevices();
    const row = change({ deletedAt: -1 });
    const response = await sync(tokenA, 0, [row]);
    expect(response.status).toBe(200);
    const body = (await response.json()) as { changes: unknown[]; skippedKeys?: string[] };
    expect(body.changes).toEqual([]);
    expect(body.skippedKeys).toEqual([row.queueKey]);
  });
});

describe("F4: tombstone purge row count", () => {
  test("rowsPurged matches the number of rows the delete actually removed", async () => {
    const { tokenA } = await pairTwoDevices();
    const device = await deviceRowForToken(tokenA);
    const now = Date.now();
    const TOMBSTONE_RETENTION_MS = 180 * 24 * 60 * 60 * 1000;
    const oldEnough = now - TOMBSTONE_RETENTION_MS - 1000;

    const insertTombstone = (queueKey: string, seq: number) =>
      env.DB.prepare(
        `INSERT INTO progress
           (groupId, queueKey, title, subtitle, artUrl, trackIndex, positionMs, trackTitle,
            updatedAt, finished, dismissed, artist, deletedAt, seq, lastWriterDeviceId)
         VALUES (?, ?, 't', 's', NULL, 0, 0, 't', ?, 0, 1, 'a', ?, ?, ?)`
      ).bind(device.groupId, queueKey, oldEnough, oldEnough, seq, device.id);

    await env.DB.batch([
      insertTombstone("k1", 1),
      insertTombstone("k2", 2),
      env.DB.prepare("UPDATE seqs SET next = 3 WHERE groupId = ?").bind(device.groupId),
    ]);

    const stats = await purgeOldTombstones(env, now);
    expect(stats.groupsPurged).toBe(1);
    expect(stats.rowsPurged).toBe(2);

    const remaining = await env.DB.prepare("SELECT COUNT(*) as c FROM progress WHERE groupId = ?")
      .bind(device.groupId)
      .first<{ c: number }>();
    expect(remaining!.c).toBe(0);

    const floor = await env.DB.prepare("SELECT retentionFloorSeq FROM seqs WHERE groupId = ?")
      .bind(device.groupId)
      .first<{ retentionFloorSeq: number }>();
    expect(floor!.retentionFloorSeq).toBe(2);
  });

  test("leaves tombstones newer than the retention window untouched", async () => {
    const { tokenA } = await pairTwoDevices();
    const device = await deviceRowForToken(tokenA);
    const now = Date.now();

    await env.DB.prepare(
      `INSERT INTO progress
         (groupId, queueKey, title, subtitle, artUrl, trackIndex, positionMs, trackTitle,
          updatedAt, finished, dismissed, artist, deletedAt, seq, lastWriterDeviceId)
       VALUES (?, 'recent', 't', 's', NULL, 0, 0, 't', ?, 0, 1, 'a', ?, 1, ?)`
    )
      .bind(device.groupId, now, now, device.id)
      .run();

    const stats = await purgeOldTombstones(env, now);
    expect(stats.groupsPurged).toBe(0);
    expect(stats.rowsPurged).toBe(0);

    const remaining = await env.DB.prepare("SELECT COUNT(*) as c FROM progress WHERE groupId = ?")
      .bind(device.groupId)
      .first<{ c: number }>();
    expect(remaining!.c).toBe(1);
  });
});

// Exercises applyIncomingTableChanges directly to confirm it's usable as a standalone unit (the
// F2 test above already covers it indirectly via the full /sync round trip).
describe("applyIncomingTableChanges", () => {
  test("accepts a change for a brand-new key", async () => {
    const { tokenA } = await pairTwoDevices();
    const device = await deviceRowForToken(tokenA);
    const accepted = await applyIncomingTableChanges(
      env,
      device,
      SYNC_TABLES.progress,
      [change({ queueKey: "direct-key" }) as never],
      Date.now()
    );
    expect(accepted).toBe(1);
    const stored = await env.DB.prepare("SELECT trackTitle, seq FROM progress WHERE groupId = ? AND queueKey = ?")
      .bind(device.groupId, "direct-key")
      .first<{ trackTitle: string; seq: number }>();
    expect(stored?.trackTitle).toBe("Track One");
    expect(stored?.seq).toBe(1);
  });
});

describe("security audit #475: request-size and field caps", () => {
  const freshIp = () => ({ "CF-Connecting-IP": crypto.randomUUID() });

  test("/pair/start rejects an oversized body with 413 before touching D1", async () => {
    const before = await env.DB.prepare("SELECT COUNT(*) AS n FROM groups").first<{ n: number }>();
    const res = await call(
      req("/pair/start", {
        method: "POST",
        headers: freshIp(),
        body: JSON.stringify({ deviceName: "x".repeat(100_000), platform: "test" }),
      })
    );
    expect(res.status).toBe(413);
    const after = await env.DB.prepare("SELECT COUNT(*) AS n FROM groups").first<{ n: number }>();
    expect(after!.n).toBe(before!.n);
  });

  test("/pair/start rejects an over-long deviceName with 400 and creates no group", async () => {
    const before = await env.DB.prepare("SELECT COUNT(*) AS n FROM groups").first<{ n: number }>();
    const res = await call(
      req("/pair/start", {
        method: "POST",
        headers: freshIp(),
        body: JSON.stringify({ deviceName: "x".repeat(129), platform: "test" }),
      })
    );
    expect(res.status).toBe(400);
    const after = await env.DB.prepare("SELECT COUNT(*) AS n FROM groups").first<{ n: number }>();
    expect(after!.n).toBe(before!.n);
  });

  test("/pair/claim rejects an over-long platform with 400", async () => {
    const { code } = await pairStart();
    const res = await call(
      req("/pair/claim", {
        method: "POST",
        body: JSON.stringify({ code, deviceName: "b", platform: "p".repeat(33) }),
      })
    );
    expect(res.status).toBe(400);
  });

  test("/sync enforces the body cap on a chunked upload with no Content-Length", async () => {
    const { deviceToken } = await pairStart();
    const big = JSON.stringify({ since: 0, changes: [], pad: "x".repeat(2 * 1024 * 1024 + 10) });
    const stream = new ReadableStream({
      start(controller) {
        controller.enqueue(new TextEncoder().encode(big));
        controller.close();
      },
    });
    const res = await call(
      new Request("https://sync.test/sync", {
        method: "POST",
        headers: { Authorization: `Bearer ${deviceToken}` },
        body: stream,
        duplex: "half",
      } as RequestInit)
    );
    expect(res.status).toBe(413);
  });
});

// Guard each test pins in src/index.ts. Each was mutation-checked (guard disabled -> only that
// test fails), because these tests pass against the pre-#814 base only if the guard already
// existed there, so a green run alone proves nothing about them:
//  - 413 on >500 favoriteArtistChanges      -> the MAX_CHANGES_PER_SYNC check on favoriteArtistChanges
//  - 400 non-array favoriteArtistChanges    -> the Array.isArray check in parseSyncBody
//  - 400 artistKey >512 / empty             -> text() max length / the empty-key check in parseFavoriteArtistFields
//  - 400 negative deletedAt / non-int updatedAt -> optionalNonNegativeInt / int() in parseFavoriteArtistFields
//  - GET /devices 401                       -> authenticate() check in handleDevicesList
//  - GET /devices group boundary            -> `WHERE groupId = ?` in handleDevicesList
//  - DELETE /devices/:id 401 / 404 / 403    -> authenticate() check / missing-target / cross-group check in handleDeviceRevoke
//  - revoke + immediate 401 + hidden in list -> `UPDATE devices SET revokedAt` and `revokedAt IS NULL` in the list
//  - purgeOldTombstones favorites           -> favorite_artists DELETE and its meta.changes in rowsPurged
describe("security audit #804: route authorization, isolation, and favorite artist caps", () => {
  test("/sync rejects favoriteArtistChanges exceeding 500 entries with 413", async () => {
    const { tokenA } = await pairTwoDevices();
    const overSized = Array.from({ length: 501 }, (_, i) => ({
      artistKey: `artist-${i}`,
      updatedAt: 1000,
    }));
    const res = await sync(tokenA, 0, [], overSized);
    expect(res.status).toBe(413);
    const body = (await res.json()) as { error: string };
    expect(body.error).toContain("favoriteArtistChanges exceeds 500 entries");
  });

  test("/sync rejects non-array favoriteArtistChanges with 400", async () => {
    const { tokenA } = await pairTwoDevices();
    const res = await call(
      req("/sync", {
        method: "POST",
        headers: { authorization: `Bearer ${tokenA}` },
        body: JSON.stringify({ since: 0, changes: [], favoriteArtistChanges: "not-an-array" }),
      })
    );
    expect(res.status).toBe(400);
    const body = (await res.json()) as { error: string };
    expect(body.error).toContain("favoriteArtistChanges must be an array when present");
  });

  test("/sync skips an over-long artistKey and returns it in skippedKeys", async () => {
    const { tokenA } = await pairTwoDevices();
    const longKey = "x".repeat(513);
    const res = await sync(tokenA, 0, [], [{ artistKey: longKey, updatedAt: 1000 }]);
    expect(res.status).toBe(200);
    const body = (await res.json()) as { favoriteArtistChanges: unknown[]; skippedKeys?: string[] };
    expect(body.favoriteArtistChanges).toEqual([]);
    expect(body.skippedKeys).toEqual([longKey]);
  });

  test("/sync skips an empty artistKey and returns fallback key in skippedKeys", async () => {
    const { tokenA } = await pairTwoDevices();
    const res = await sync(tokenA, 0, [], [{ artistKey: "", updatedAt: 1000 }]);
    expect(res.status).toBe(200);
    const body = (await res.json()) as { favoriteArtistChanges: unknown[]; skippedKeys?: string[] };
    expect(body.favoriteArtistChanges).toEqual([]);
    expect(body.skippedKeys).toEqual(["favorite_artists[0]"]);
  });

  test("/sync skips negative deletedAt in favoriteArtistChanges and returns key in skippedKeys", async () => {
    const { tokenA } = await pairTwoDevices();
    const res = await sync(tokenA, 0, [], [{ artistKey: "phish", updatedAt: 1000, deletedAt: -1 }]);
    expect(res.status).toBe(200);
    const body = (await res.json()) as { favoriteArtistChanges: unknown[]; skippedKeys?: string[] };
    expect(body.favoriteArtistChanges).toEqual([]);
    expect(body.skippedKeys).toEqual(["phish"]);
  });

  test("/sync skips non-integer updatedAt in favoriteArtistChanges and returns key in skippedKeys", async () => {
    const { tokenA } = await pairTwoDevices();
    const res = await sync(tokenA, 0, [], [{ artistKey: "phish", updatedAt: "invalid" as never }]);
    expect(res.status).toBe(200);
    const body = (await res.json()) as { favoriteArtistChanges: unknown[]; skippedKeys?: string[] };
    expect(body.favoriteArtistChanges).toEqual([]);
    expect(body.skippedKeys).toEqual(["phish"]);
  });

  test("GET /devices returns 401 when unauthenticated", async () => {
    const res = await call(req("/devices", { method: "GET" }));
    expect(res.status).toBe(401);
    const body = (await res.json()) as { error: string };
    expect(body.error).toBe("unauthorized");
  });

  test("GET /devices lists group devices and respects group boundaries", async () => {
    const group1 = await pairTwoDevices();
    const group2 = await pairTwoDevices();

    const res1 = await call(
      req("/devices", { method: "GET", headers: { authorization: `Bearer ${group1.tokenA}` } })
    );
    expect(res1.status).toBe(200);
    const body1 = (await res1.json()) as { devices: { deviceId: string; isSelf: boolean }[] };
    expect(body1.devices).toHaveLength(2);
    expect(body1.devices.filter((d) => d.isSelf)).toHaveLength(1);

    // Group 2's devices are isolated from Group 1's device list
    const res2 = await call(
      req("/devices", { method: "GET", headers: { authorization: `Bearer ${group2.tokenA}` } })
    );
    expect(res2.status).toBe(200);
    const body2 = (await res2.json()) as { devices: { deviceId: string }[] };
    expect(body2.devices).toHaveLength(2);
    const group1Ids = new Set(body1.devices.map((d) => d.deviceId));
    for (const d of body2.devices) {
      expect(group1Ids.has(d.deviceId)).toBe(false);
    }
  });

  test("DELETE /devices/:id requires authentication and returns 401 without bearer token", async () => {
    const res = await call(req("/devices/some-device-id", { method: "DELETE" }));
    expect(res.status).toBe(401);
    const body = (await res.json()) as { error: string };
    expect(body.error).toBe("unauthorized");
  });

  test("DELETE /devices/:id returns 404 for unknown device id", async () => {
    const { tokenA } = await pairTwoDevices();
    const res = await call(
      req("/devices/non-existent-device", {
        method: "DELETE",
        headers: { authorization: `Bearer ${tokenA}` },
      })
    );
    expect(res.status).toBe(404);
    const body = (await res.json()) as { error: string };
    expect(body.error).toBe("no such device");
  });

  test("DELETE /devices/:id rejects revoking a device in another group with 403", async () => {
    const group1 = await pairTwoDevices();
    const group2A = await pairStart("g2-dev-a");

    const res = await call(
      req(`/devices/${group2A.deviceId}`, {
        method: "DELETE",
        headers: { authorization: `Bearer ${group1.tokenA}` },
      })
    );
    expect(res.status).toBe(403);
    const body = (await res.json()) as { error: string };
    expect(body.error).toContain("not in your group");

    const target = await env.DB.prepare("SELECT revokedAt FROM devices WHERE id = ?")
      .bind(group2A.deviceId)
      .first<{ revokedAt: number | null }>();
    expect(target?.revokedAt).toBeNull();
  });

  test("DELETE /devices/:id revokes a device in the same group and immediately rejects its sync requests with 401", async () => {
    const a = await pairStart("dev-a");
    const b = await pairClaim(a.code, "dev-b");

    // Device B can sync before revocation
    const beforeRes = await sync(b.deviceToken, 0, []);
    expect(beforeRes.status).toBe(200);

    // Device A revokes Device B
    const revokeRes = await call(
      req(`/devices/${b.deviceId}`, {
        method: "DELETE",
        headers: { authorization: `Bearer ${a.deviceToken}` },
      })
    );
    expect(revokeRes.status).toBe(200);

    // Device B is immediately rejected on next sync
    const afterRes = await sync(b.deviceToken, 0, []);
    expect(afterRes.status).toBe(401);

    // Device B is omitted from GET /devices
    const listRes = await call(
      req("/devices", { method: "GET", headers: { authorization: `Bearer ${a.deviceToken}` } })
    );
    const listBody = (await listRes.json()) as { devices: { deviceId: string }[] };
    expect(listBody.devices.map((d) => d.deviceId)).toEqual([a.deviceId]);
  });

  test("purgeOldTombstones purges favorite_artists tombstones and counts them", async () => {
    const { tokenA } = await pairTwoDevices();
    const device = await deviceRowForToken(tokenA);
    const now = Date.now();
    const TOMBSTONE_RETENTION_MS = 180 * 24 * 60 * 60 * 1000;
    const oldEnough = now - TOMBSTONE_RETENTION_MS - 1000;

    await env.DB.prepare(
      `INSERT INTO favorite_artists
         (groupId, artistKey, updatedAt, deletedAt, seq, lastWriterDeviceId)
       VALUES (?, 'old-artist', ?, ?, 5, ?)`
    )
      .bind(device.groupId, oldEnough, oldEnough, device.id)
      .run();

    const stats = await purgeOldTombstones(env, now);
    expect(stats.groupsPurged).toBe(1);
    expect(stats.rowsPurged).toBe(1);

    const remaining = await env.DB.prepare(
      "SELECT COUNT(*) AS c FROM favorite_artists WHERE groupId = ? AND artistKey = 'old-artist'"
    )
      .bind(device.groupId)
      .first<{ c: number }>();
    expect(remaining!.c).toBe(0);

    const floor = await env.DB.prepare("SELECT retentionFloorSeq FROM seqs WHERE groupId = ?")
      .bind(device.groupId)
      .first<{ retentionFloorSeq: number }>();
    expect(floor!.retentionFloorSeq).toBe(5);
  });
});

describe("#832: token rotation under concurrent requests", () => {
  test("every token handed back by racing rotations still authenticates", async () => {
    const { tokenA } = await pairTwoDevices();
    const device = await deviceRowForToken(tokenA);
    // Past the 90-day rotation age, so the next /sync rotates.
    await env.DB.prepare("UPDATE devices SET tokenIssuedAt = ? WHERE id = ?")
      .bind(Date.now() - 91 * 24 * 60 * 60 * 1000, device.id)
      .run();

    // Park each rotation UPDATE until both requests have reached it, so both have already
    // read the same pre-rotation device row — the interleaving seen live when a client fires
    // two launch-time syncs at once. Same bind-patching approach as the F2 test above.
    const originalPrepare = env.DB.prepare.bind(env.DB);
    let arrived = 0;
    let releaseBarrier: () => void;
    const barrier = new Promise<void>((resolve) => {
      releaseBarrier = resolve;
    });
    env.DB.prepare = ((sql: string) => {
      const stmt = originalPrepare(sql);
      if (sql.includes("SET previousTokenHash")) {
        const originalBind = stmt.bind.bind(stmt);
        // eslint-disable-next-line @typescript-eslint/no-explicit-any
        (stmt as any).bind = (...bindArgs: unknown[]) => {
          const bound = originalBind(...bindArgs);
          const originalRun = bound.run.bind(bound);
          // eslint-disable-next-line @typescript-eslint/no-explicit-any
          (bound as any).run = async (...args: unknown[]) => {
            arrived += 1;
            if (arrived >= 2) releaseBarrier!();
            await barrier;
            // eslint-disable-next-line @typescript-eslint/no-explicit-any
            return (originalRun as any)(...args);
          };
          return bound;
        };
      }
      return stmt;
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
    }) as any;

    let responses: Response[];
    try {
      responses = await Promise.all([sync(tokenA, 0, []), sync(tokenA, 0, [])]);
    } finally {
      releaseBarrier!();
      env.DB.prepare = originalPrepare;
    }
    expect(arrived).toBe(2);

    for (const response of responses) expect(response.status).toBe(200);
    const handedBack = responses
      .map((r) => r.headers.get("X-Sync-Token-Rotated"))
      .filter((t): t is string => t !== null);
    expect(handedBack.length).toBeGreaterThan(0);

    // A client keeps whichever response it processed last, so each token it could end up
    // holding — any rotated one, or the old one if no header came back — must still work.
    for (const token of [...handedBack, tokenA]) {
      const followUp = await sync(token, 0, []);
      expect(followUp.status).toBe(200);
    }
  });
});

// ---------------------------------------------------------------- favorite shows (#915)

function showChange(overrides: Partial<Record<string, unknown>> = {}): Record<string, unknown> {
  return {
    showKey: "billy-strings/2026-11-21",
    artistKey: "billy-strings",
    artistName: "Billy Strings",
    date: "2026-11-21",
    venue: "Madison Square Garden",
    location: "New York, NY",
    updatedAt: 1000,
    deletedAt: null,
    ...overrides,
  };
}

async function syncShows(
  token: string,
  since: number,
  favoriteShowChanges: Record<string, unknown>[] | undefined
) {
  const body: Record<string, unknown> = { since, changes: [] };
  if (favoriteShowChanges !== undefined) body.favoriteShowChanges = favoriteShowChanges;
  return call(
    req("/sync", {
      method: "POST",
      headers: { authorization: `Bearer ${token}` },
      body: JSON.stringify(body),
    })
  );
}

type ShowWire = { showKey: string; deletedAt: number | null; updatedAt: number; venue: string | null };

describe("favorite shows (#915)", () => {
  test("push on device A is pulled on device B, and a tombstone propagates", async () => {
    const { tokenA, tokenB } = await pairTwoDevices();
    const push = await syncShows(tokenA, 0, [showChange()]);
    expect(push.status).toBe(200);

    const pull = (await (await syncShows(tokenB, 0, [])).json()) as { favoriteShowChanges: ShowWire[] };
    expect(pull.favoriteShowChanges).toHaveLength(1);
    expect(pull.favoriteShowChanges[0]).toEqual(showChange());

    await syncShows(tokenA, 0, [showChange({ updatedAt: 2000, deletedAt: 2000 })]);
    const after = (await (await syncShows(tokenB, 0, [])).json()) as { favoriteShowChanges: ShowWire[] };
    expect(after.favoriteShowChanges).toHaveLength(1);
    expect(after.favoriteShowChanges[0]).toMatchObject({ deletedAt: 2000, updatedAt: 2000 });
  });

  test("an older updatedAt loses last-writer-wins", async () => {
    const { tokenA, tokenB } = await pairTwoDevices();
    await syncShows(tokenA, 0, [showChange({ updatedAt: 2000, venue: "New" })]);
    await syncShows(tokenB, 0, [showChange({ updatedAt: 1500, venue: "Stale", deletedAt: 1500 })]);
    const body = (await (await syncShows(tokenA, 0, [])).json()) as { favoriteShowChanges: ShowWire[] };
    expect(body.favoriteShowChanges).toHaveLength(1);
    expect(body.favoriteShowChanges[0]).toMatchObject({ updatedAt: 2000, venue: "New", deletedAt: null });
  });

  test("the same date for different artists are independent rows", async () => {
    const { tokenA } = await pairTwoDevices();
    await syncShows(tokenA, 0, [
      showChange(),
      showChange({ showKey: "phish/2026-11-21", artistKey: "phish", artistName: "Phish" }),
    ]);
    await syncShows(tokenA, 0, [showChange({ updatedAt: 3000, deletedAt: 3000 })]);
    const body = (await (await syncShows(tokenA, 0, [])).json()) as { favoriteShowChanges: ShowWire[] };
    const byKey = Object.fromEntries(body.favoriteShowChanges.map((r) => [r.showKey, r]));
    expect(Object.keys(byKey).sort()).toEqual(["billy-strings/2026-11-21", "phish/2026-11-21"]);
    expect(byKey["billy-strings/2026-11-21"].deletedAt).toBe(3000);
    expect(byKey["phish/2026-11-21"].deletedAt).toBeNull();
  });

  test("a request without favoriteShowChanges gets no such field and still syncs other data", async () => {
    const { tokenA, tokenB } = await pairTwoDevices();
    await syncShows(tokenA, 0, [showChange()]);
    const pushed = (await (await syncShows(tokenB, 0, [])).json()) as { favoriteShowChanges: ShowWire[] };
    expect(pushed.favoriteShowChanges).toHaveLength(1);
    expect(pushed.favoriteShowChanges).toEqual([showChange()]);
    await sync(tokenA, 0, [change({ queueKey: "q1" })], [favoriteChange()]);

    const res = await syncShows(tokenB, 0, undefined);
    expect(res.status).toBe(200);
    const body = (await res.json()) as Record<string, unknown>;
    expect("favoriteShowChanges" in body).toBe(false);
    expect((body.changes as unknown[]).length).toBe(1);
    // Artist-aware request without the show field: artists still work, shows stay absent.
    const aware = (await (await sync(tokenB, 0, [])).json()) as Record<string, unknown>;
    expect("favoriteShowChanges" in aware).toBe(false);
    expect((aware.favoriteArtistChanges as unknown[]).length).toBe(1);

    const showAware = (await (await syncShows(tokenB, 0, [])).json()) as { favoriteShowChanges: ShowWire[] };
    expect(showAware.favoriteShowChanges).toEqual([showChange()]);
  });

  test("validation skips bad individual rows with skippedKeys and rejects whole-request violations with 400/413", async () => {
    const { tokenA } = await pairTwoDevices();
    const cases: [Record<string, unknown>, string][] = [
      [showChange({ date: "2026-1-21", showKey: "billy-strings/2026-1-21" }), "billy-strings/2026-1-21"],
      [showChange({ showKey: "phish/2026-11-21" }), "phish/2026-11-21"],
      [showChange({ showKey: "" }), "favorite_shows[0]"],
      [showChange({ artistKey: "", showKey: "/2026-11-21" }), "/2026-11-21"],
      [showChange({ updatedAt: 1.5 }), "billy-strings/2026-11-21"],
      [showChange({ venue: 5 }), "billy-strings/2026-11-21"],
    ];
    for (const [bad, expectedKey] of cases) {
      const res = await syncShows(tokenA, 0, [bad]);
      expect(res.status, expectedKey).toBe(200);
      const body = (await res.json()) as { favoriteShowChanges: unknown[]; skippedKeys?: string[] };
      expect(body.favoriteShowChanges).toEqual([]);
      expect(body.skippedKeys).toEqual([expectedKey]);
    }
    const nonArray = await call(
      req("/sync", {
        method: "POST",
        headers: { authorization: `Bearer ${tokenA}` },
        body: JSON.stringify({ since: 0, changes: [], favoriteShowChanges: "x" }),
      })
    );
    expect(nonArray.status).toBe(400);
    const tooMany = await syncShows(
      tokenA,
      0,
      Array.from({ length: 501 }, () => showChange())
    );
    expect(tooMany.status).toBe(413);
  });

  test("tombstones older than 180 days are purged", async () => {
    const { tokenA } = await pairTwoDevices();
    const device = await deviceRowForToken(tokenA);
    const now = Date.now();
    const old = now - 181 * 24 * 60 * 60 * 1000;
    await syncShows(tokenA, 0, [showChange({ updatedAt: old, deletedAt: old })]);
    const stats = await purgeOldTombstones(env, now);
    expect(stats.rowsPurged).toBe(1);
    const left = await env.DB.prepare("SELECT COUNT(*) as c FROM favorite_shows WHERE groupId = ?")
      .bind(device.groupId)
      .first<{ c: number }>();
    expect(left!.c).toBe(0);
  });
});

describe("favorite shows: review fixes (#915)", () => {
  test("a show written by another device mid-pull does not hide that device's progress", async () => {
    const { tokenA, tokenB } = await pairTwoDevices();
    const deviceB = await deviceRowForToken(tokenB);
    const originalPrepare = env.DB.prepare.bind(env.DB);
    let injected = false;
    // Device B pushes progress then a show after A's progress query but before A's show query.
    (env.DB as any).prepare = (sql: string) => {
      const stmt = originalPrepare(sql);
      if (!sql.startsWith("SELECT * FROM favorite_shows")) return stmt;
      return {
        bind: (...args: unknown[]) => ({
          all: async () => {
            if (!injected) {
              injected = true;
              await originalPrepare("UPDATE seqs SET next = next + 2 WHERE groupId = ?").bind(deviceB.groupId).run();
              const next = (await originalPrepare("SELECT next FROM seqs WHERE groupId = ?")
                .bind(deviceB.groupId)
                .first<{ next: number }>())!.next;
              await originalPrepare(
                `INSERT INTO progress
                   (groupId, queueKey, title, subtitle, artUrl, trackIndex, positionMs, trackTitle,
                    updatedAt, finished, dismissed, artist, deletedAt, seq, lastWriterDeviceId)
                 VALUES (?, 'late', 't', 's', NULL, 0, 0, 't', 5, 0, 0, 'a', NULL, ?, ?)`
              ).bind(deviceB.groupId, next - 2, deviceB.id).run();
              await originalPrepare(
                `INSERT INTO favorite_shows
                   (groupId, showKey, artistKey, artistName, date, venue, location, updatedAt, deletedAt, seq, lastWriterDeviceId)
                 VALUES (?, 'phish/2026-11-21', 'phish', 'Phish', '2026-11-21', NULL, NULL, 5, NULL, ?, ?)`
              ).bind(deviceB.groupId, next - 1, deviceB.id).run();
            }
            return stmt.bind(...args).all();
          },
        }),
      } as unknown as D1PreparedStatement;
    };
    let first: { seq: number; changes: { queueKey: string }[] };
    try {
      first = (await (await syncShows(tokenA, 0, [])).json()) as typeof first;
    } finally {
      env.DB.prepare = originalPrepare;
    }
    const second = (await (await syncShows(tokenA, first.seq, [])).json()) as typeof first;
    const seen = [...first.changes, ...second.changes].map((c) => c.queueKey);
    expect(seen).toContain("late");
  });

  test("a stale tombstone cannot overwrite a newer favorite committed after the lookup", async () => {
    const { tokenA } = await pairTwoDevices();
    const device = await deviceRowForToken(tokenA);
    await applyIncomingTableChanges(
      env,
      device,
      SYNC_TABLES.favoriteShows,
      [showChange({ updatedAt: 500 }) as any],
      Date.now()
    );

    const originalBatch = env.DB.batch.bind(env.DB);
    (env.DB as any).batch = async (stmts: D1PreparedStatement[]) => {
      // Another device's newer favorite lands between our existence lookup and our write.
      await env.DB.prepare(
        "UPDATE favorite_shows SET updatedAt = 2000, deletedAt = NULL WHERE groupId = ?"
      ).bind(device.groupId).run();
      return originalBatch(stmts);
    };
    try {
      await applyIncomingTableChanges(
        env,
        device,
        SYNC_TABLES.favoriteShows,
        [showChange({ updatedAt: 1000, deletedAt: 1000 }) as any],
        Date.now()
      );
    } finally {
      env.DB.batch = originalBatch;
    }
    const row = await env.DB.prepare("SELECT updatedAt, deletedAt FROM favorite_shows WHERE groupId = ?")
      .bind(device.groupId)
      .first<{ updatedAt: number; deletedAt: number | null }>();
    expect(row).toEqual({ updatedAt: 2000, deletedAt: null });
  });

  test("show favorites require auth and never cross groups", async () => {
    const { tokenA } = await pairTwoDevices();
    await syncShows(tokenA, 0, [showChange()]);

    const unauth = await call(
      req("/sync", { method: "POST", body: JSON.stringify({ since: 0, changes: [], favoriteShowChanges: [showChange()] }) })
    );
    expect(unauth.status).toBe(401);
    const bad = await call(
      req("/sync", {
        method: "POST",
        headers: { authorization: "Bearer not-a-token" },
        body: JSON.stringify({ since: 0, changes: [], favoriteShowChanges: [] }),
      })
    );
    expect(bad.status).toBe(401);

    const other = await pairStart("other-group");
    const otherPull = (await (await syncShows(other.deviceToken, 0, [])).json()) as { favoriteShowChanges: unknown[] };
    expect(otherPull.favoriteShowChanges).toEqual([]);
    // The other group writing the same showKey must not touch group A's row.
    await syncShows(other.deviceToken, 0, [showChange({ updatedAt: 9000, deletedAt: 9000 })]);
    const aPull = (await (await syncShows(tokenA, 0, [])).json()) as { favoriteShowChanges: ShowWire[] };
    expect(aPull.favoriteShowChanges).toHaveLength(1);
    expect(aPull.favoriteShowChanges[0]).toMatchObject({ updatedAt: 1000, deletedAt: null });
  });
});

// ---------------------------------------------------------------- liked tracks (#972)

function likedTrackChange(overrides: Partial<Record<string, unknown>> = {}): Record<string, unknown> {
  return {
    trackKey: "relisten-track-uuid-1",
    backend: "relisten",
    title: "Tweezer",
    showDate: "1997-11-17",
    artistName: "Phish",
    artistSlug: "phish",
    recordingId: "rec-123",
    venueName: "McNichols Sports Arena",
    durationMs: 1234000,
    artUrl: "https://example.com/art.jpg",
    streamUrl: "https://example.com/tweezer.mp3",
    sourceUrl: null,
    sourceTitle: null,
    likedAt: 1000,
    updatedAt: 1000,
    deletedAt: null,
    ...overrides,
  };
}

async function syncLikedTracks(
  token: string,
  since: number,
  likedTrackChanges: Record<string, unknown>[] | undefined
) {
  const body: Record<string, unknown> = { since, changes: [] };
  if (likedTrackChanges !== undefined) body.likedTrackChanges = likedTrackChanges;
  return call(
    req("/sync", {
      method: "POST",
      headers: { authorization: `Bearer ${token}` },
      body: JSON.stringify(body),
    })
  );
}

type LikedTrackWire = {
  trackKey: string;
  backend: string;
  title: string;
  updatedAt: number;
  deletedAt: number | null;
};

describe("liked tracks (#972)", () => {
  test("push+pull round trip for relisten, archive:, and m3u: keys, and tombstone propagates", async () => {
    const { tokenA, tokenB } = await pairTwoDevices();
    const relistenTrack = likedTrackChange();
    const archiveTrack = likedTrackChange({
      trackKey: "archive:gd1977-05-08.sbd/gd77-05-08d1t01.mp3",
      backend: "archive",
      title: "Minglewood Blues",
      showDate: "1977-05-08",
      artistName: "Grateful Dead",
      artistSlug: null,
      recordingId: null,
      venueName: null,
      streamUrl: "https://archive.org/download/gd1977-05-08.sbd/gd77-05-08d1t01.mp3",
      sourceUrl: null,
      sourceTitle: "Grateful Dead Live at Barton Hall",
    });
    const m3uTrack = likedTrackChange({
      trackKey: `m3u:${"a".repeat(64)}/0`,
      backend: "m3u",
      title: "Stream Track 1",
      showDate: "",
      artistName: "Curated",
      artistSlug: null,
      recordingId: null,
      venueName: null,
      streamUrl: "https://cdn.example.com/track1.mp3",
      sourceUrl: "https://example.com/playlist.m3u",
      sourceTitle: "Road Trip Mix",
    });

    const push = await syncLikedTracks(tokenA, 0, [relistenTrack, archiveTrack, m3uTrack]);
    expect(push.status).toBe(200);

    const pull = (await (await syncLikedTracks(tokenB, 0, [])).json()) as {
      likedTrackChanges: LikedTrackWire[];
    };
    expect(pull.likedTrackChanges).toHaveLength(3);
    expect(pull.likedTrackChanges).toEqual([relistenTrack, archiveTrack, m3uTrack]);

    await syncLikedTracks(tokenA, 0, [
      likedTrackChange({
        trackKey: archiveTrack.trackKey,
        backend: "archive",
        updatedAt: 2000,
        deletedAt: 2000,
      }),
    ]);
    const after = (await (await syncLikedTracks(tokenB, 0, [])).json()) as {
      likedTrackChanges: LikedTrackWire[];
    };
    expect(after.likedTrackChanges).toHaveLength(3);
    const updatedArchive = after.likedTrackChanges.find((t) => t.trackKey === archiveTrack.trackKey);
    expect(updatedArchive).toMatchObject({ deletedAt: 2000, updatedAt: 2000 });
  });

  test("an older updatedAt loses last-writer-wins", async () => {
    const { tokenA, tokenB } = await pairTwoDevices();
    await syncLikedTracks(tokenA, 0, [likedTrackChange({ updatedAt: 2000, title: "New Title" })]);
    await syncLikedTracks(tokenB, 0, [
      likedTrackChange({ updatedAt: 1500, title: "Stale Title", deletedAt: 1500 }),
    ]);
    const body = (await (await syncLikedTracks(tokenA, 0, [])).json()) as {
      likedTrackChanges: LikedTrackWire[];
    };
    expect(body.likedTrackChanges).toHaveLength(1);
    expect(body.likedTrackChanges[0]).toMatchObject({
      updatedAt: 2000,
      title: "New Title",
      deletedAt: null,
    });
  });

  test("a stale tombstone cannot overwrite a newer liked track committed after the lookup", async () => {
    const { tokenA } = await pairTwoDevices();
    const device = await deviceRowForToken(tokenA);
    await applyIncomingTableChanges(
      env,
      device,
      SYNC_TABLES.likedTracks,
      [likedTrackChange({ updatedAt: 500 }) as any],
      Date.now()
    );

    const originalBatch = env.DB.batch.bind(env.DB);
    (env.DB as any).batch = async (stmts: D1PreparedStatement[]) => {
      await env.DB.prepare(
        "UPDATE liked_tracks SET updatedAt = 2000, deletedAt = NULL WHERE groupId = ?"
      )
        .bind(device.groupId)
        .run();
      return originalBatch(stmts);
    };
    try {
      await applyIncomingTableChanges(
        env,
        device,
        SYNC_TABLES.likedTracks,
        [likedTrackChange({ updatedAt: 1000, deletedAt: 1000 }) as any],
        Date.now()
      );
    } finally {
      env.DB.batch = originalBatch;
    }
    const row = await env.DB.prepare("SELECT updatedAt, deletedAt FROM liked_tracks WHERE groupId = ?")
      .bind(device.groupId)
      .first<{ updatedAt: number; deletedAt: number | null }>();
    expect(row).toEqual({ updatedAt: 2000, deletedAt: null });
  });

  test("rejects echo write at equal updatedAt so pulled artistName is not overwritten", async () => {
    const { tokenA, tokenB } = await pairTwoDevices();
    await syncLikedTracks(tokenA, 0, [
      likedTrackChange({
        trackKey: "gd-1",
        artistName: "Grateful Dead",
        artistSlug: "grateful-dead",
        updatedAt: 1000,
      }),
    ]);

    // Device B echoes the same updatedAt with a degraded artistName (the slug).
    await syncLikedTracks(tokenB, 0, [
      likedTrackChange({
        trackKey: "gd-1",
        artistName: "grateful-dead",
        artistSlug: "grateful-dead",
        updatedAt: 1000,
      }),
    ]);

    const pull = (await (await syncLikedTracks(tokenA, 0, [])).json()) as {
      likedTrackChanges: LikedTrackWire[];
    };
    expect(pull.likedTrackChanges).toHaveLength(1);
    expect(pull.likedTrackChanges[0].artistName).toBe("Grateful Dead");
  });

  test("a client omitting likedTrackChanges still syncs progress and favorites and gets no likedTrackChanges", async () => {
    const { tokenA, tokenB } = await pairTwoDevices();
    await syncLikedTracks(tokenA, 0, [likedTrackChange()]);
    await sync(tokenA, 0, [change({ queueKey: "q1" })], [favoriteChange()]);

    // Legacy client omitting likedTrackChanges (and favoriteShowChanges)
    const legacyRes = await sync(tokenB, 0, []);
    expect(legacyRes.status).toBe(200);
    const legacyBody = (await legacyRes.json()) as Record<string, unknown>;
    expect("likedTrackChanges" in legacyBody).toBe(false);
    expect((legacyBody.changes as unknown[]).length).toBe(1);
    expect((legacyBody.favoriteArtistChanges as unknown[]).length).toBe(1);

    // Show-aware client omitting likedTrackChanges still gets no likedTrackChanges
    const showOnlyRes = await syncShows(tokenB, 0, []);
    expect(showOnlyRes.status).toBe(200);
    const showOnlyBody = (await showOnlyRes.json()) as Record<string, unknown>;
    expect("likedTrackChanges" in showOnlyBody).toBe(false);

    // Liked-track-aware client receives the track
    const awareBody = (await (await syncLikedTracks(tokenB, 0, [])).json()) as {
      likedTrackChanges: LikedTrackWire[];
    };
    expect(awareBody.likedTrackChanges).toEqual([likedTrackChange()]);
  });

  test("validation skips backend/prefix mismatches and malformed rows with skippedKeys, and rejects whole-request violations with 400/413", async () => {
    const { tokenA } = await pairTwoDevices();
    const longTrackKey = "x".repeat(601);
    const cases: [Record<string, unknown>, string][] = [
      [likedTrackChange({ backend: "archive", trackKey: "relisten-uuid" }), "relisten-uuid"],
      [likedTrackChange({ backend: "relisten", trackKey: "archive:id/file.mp3" }), "archive:id/file.mp3"],
      [likedTrackChange({ backend: "m3u", trackKey: "relisten-uuid" }), "relisten-uuid"],
      [likedTrackChange({ backend: "relisten", trackKey: "m3u:abc/0" }), "m3u:abc/0"],
      [likedTrackChange({ backend: "archive", trackKey: "m3u:abc/0" }), "m3u:abc/0"],
      [likedTrackChange({ backend: "m3u", trackKey: "archive:id/file.mp3" }), "archive:id/file.mp3"],
      [likedTrackChange({ backend: "phishin" }), String(likedTrackChange().trackKey)],
      [likedTrackChange({ trackKey: "" }), "liked_tracks[0]"],
      [likedTrackChange({ trackKey: longTrackKey }), longTrackKey],
      [likedTrackChange({ streamUrl: `https://example.com/${"a".repeat(2000)}` }), String(likedTrackChange().trackKey)],
      [likedTrackChange({ durationMs: -1 }), String(likedTrackChange().trackKey)],
      [likedTrackChange({ likedAt: 1.5 }), String(likedTrackChange().trackKey)],
      [likedTrackChange({ updatedAt: -5 }), String(likedTrackChange().trackKey)],
    ];
    for (const [bad, expectedKey] of cases) {
      const res = await syncLikedTracks(tokenA, 0, [bad]);
      expect(res.status, expectedKey).toBe(200);
      const body = (await res.json()) as { likedTrackChanges: unknown[]; skippedKeys?: string[] };
      expect(body.likedTrackChanges).toEqual([]);
      expect(body.skippedKeys).toEqual([expectedKey]);
    }

    const nonArray = await call(
      req("/sync", {
        method: "POST",
        headers: { authorization: `Bearer ${tokenA}` },
        body: JSON.stringify({ since: 0, changes: [], likedTrackChanges: "x" }),
      })
    );
    expect(nonArray.status).toBe(400);

    const tooMany = await syncLikedTracks(
      tokenA,
      0,
      Array.from({ length: 501 }, () => likedTrackChange())
    );
    expect(tooMany.status).toBe(413);
  });

  test("tombstones older than 180 days are purged from liked_tracks", async () => {
    const { tokenA } = await pairTwoDevices();
    const device = await deviceRowForToken(tokenA);
    const now = Date.now();
    const old = now - 181 * 24 * 60 * 60 * 1000;
    await syncLikedTracks(tokenA, 0, [likedTrackChange({ updatedAt: old, deletedAt: old })]);
    const stats = await purgeOldTombstones(env, now);
    expect(stats.rowsPurged).toBe(1);
    const left = await env.DB.prepare("SELECT COUNT(*) as c FROM liked_tracks WHERE groupId = ?")
      .bind(device.groupId)
      .first<{ c: number }>();
    expect(left!.c).toBe(0);
  });

  test("liked tracks require auth and never cross groups", async () => {
    const { tokenA } = await pairTwoDevices();
    await syncLikedTracks(tokenA, 0, [likedTrackChange()]);

    const unauth = await call(
      req("/sync", {
        method: "POST",
        body: JSON.stringify({ since: 0, changes: [], likedTrackChanges: [likedTrackChange()] }),
      })
    );
    expect(unauth.status).toBe(401);

    const other = await pairStart("other-group");
    const otherPull = (await (await syncLikedTracks(other.deviceToken, 0, [])).json()) as {
      likedTrackChanges: unknown[];
    };
    expect(otherPull.likedTrackChanges).toEqual([]);

    // The other group writing the same trackKey must not touch group A's row.
    await syncLikedTracks(other.deviceToken, 0, [
      likedTrackChange({ updatedAt: 9000, deletedAt: 9000 }),
    ]);
    const aPull = (await (await syncLikedTracks(tokenA, 0, [])).json()) as {
      likedTrackChanges: LikedTrackWire[];
    };
    expect(aPull.likedTrackChanges).toHaveLength(1);
    expect(aPull.likedTrackChanges[0]).toMatchObject({ updatedAt: 1000, deletedAt: null });
  });

  test("a liked track written by another device mid-pull does not hide that device's progress", async () => {
    const { tokenA, tokenB } = await pairTwoDevices();
    const deviceB = await deviceRowForToken(tokenB);
    const originalPrepare = env.DB.prepare.bind(env.DB);
    let injected = false;
    (env.DB as any).prepare = (sql: string) => {
      const stmt = originalPrepare(sql);
      if (!sql.startsWith("SELECT * FROM liked_tracks")) return stmt;
      return {
        bind: (...args: unknown[]) => ({
          all: async () => {
            if (!injected) {
              injected = true;
              await originalPrepare("UPDATE seqs SET next = next + 2 WHERE groupId = ?")
                .bind(deviceB.groupId)
                .run();
              const next = (
                await originalPrepare("SELECT next FROM seqs WHERE groupId = ?")
                  .bind(deviceB.groupId)
                  .first<{ next: number }>()
              )!.next;
              await originalPrepare(
                `INSERT INTO progress
                   (groupId, queueKey, title, subtitle, artUrl, trackIndex, positionMs, trackTitle,
                    updatedAt, finished, dismissed, artist, deletedAt, seq, lastWriterDeviceId)
                 VALUES (?, 'late', 't', 's', NULL, 0, 0, 't', 5, 0, 0, 'a', NULL, ?, ?)`
              )
                .bind(deviceB.groupId, next - 2, deviceB.id)
                .run();
              await originalPrepare(
                `INSERT INTO liked_tracks
                   (groupId, trackKey, backend, title, showDate, artistName, artistSlug, recordingId,
                    venueName, durationMs, artUrl, streamUrl, sourceUrl, sourceTitle, likedAt, updatedAt,
                    deletedAt, seq, lastWriterDeviceId)
                 VALUES (?, 't-late', 'relisten', 'Title', '1997-11-17', 'Phish', 'phish', NULL, NULL,
                         1000, NULL, NULL, NULL, NULL, 5, 5, NULL, ?, ?)`
              )
                .bind(deviceB.groupId, next - 1, deviceB.id)
                .run();
            }
            return stmt.bind(...args).all();
          },
        }),
      } as unknown as D1PreparedStatement;
    };
    let first: { seq: number; changes: { queueKey: string }[] };
    try {
      first = (await (await syncLikedTracks(tokenA, 0, [])).json()) as typeof first;
    } finally {
      env.DB.prepare = originalPrepare;
    }
    const second = (await (await syncLikedTracks(tokenA, first.seq, [])).json()) as typeof first;
    const seen = [...first.changes, ...second.changes].map((c) => c.queueKey);
    expect(seen).toContain("late");
  });
});

// ---------------------------------------------------------------- write-time LWW + cursor (#1028)

describe("progress/favorite_artists write-time guards (#1028)", () => {
  test("a stale progress push landing after a newer write does not regress the row", async () => {
    const { tokenA } = await pairTwoDevices();
    const device = await deviceRowForToken(tokenA);
    await applyIncomingTableChanges(
      env,
      device,
      SYNC_TABLES.progress,
      [change({ updatedAt: 500, positionMs: 1 }) as any],
      Date.now()
    );

    const originalBatch = env.DB.batch.bind(env.DB);
    (env.DB as any).batch = async (stmts: D1PreparedStatement[]) => {
      // Another device's newer position lands between our lookup and our write.
      await env.DB.prepare("UPDATE progress SET updatedAt = 2000, positionMs = 9999 WHERE groupId = ?")
        .bind(device.groupId)
        .run();
      return originalBatch(stmts);
    };
    try {
      await applyIncomingTableChanges(
        env,
        device,
        SYNC_TABLES.progress,
        [change({ updatedAt: 1000, positionMs: 5 }) as any],
        Date.now()
      );
    } finally {
      env.DB.batch = originalBatch;
    }
    const row = await env.DB.prepare("SELECT updatedAt, positionMs FROM progress WHERE groupId = ?")
      .bind(device.groupId)
      .first<{ updatedAt: number; positionMs: number }>();
    expect(row).toEqual({ updatedAt: 2000, positionMs: 9999 });
  });

  test("a stale favorite-artist tombstone cannot overwrite a newer favorite committed after the lookup", async () => {
    const { tokenA } = await pairTwoDevices();
    const device = await deviceRowForToken(tokenA);
    await applyIncomingTableChanges(
      env,
      device,
      SYNC_TABLES.favoriteArtists,
      [favoriteChange({ updatedAt: 500 }) as any],
      Date.now()
    );

    const originalBatch = env.DB.batch.bind(env.DB);
    (env.DB as any).batch = async (stmts: D1PreparedStatement[]) => {
      await env.DB.prepare("UPDATE favorite_artists SET updatedAt = 2000, deletedAt = NULL WHERE groupId = ?")
        .bind(device.groupId)
        .run();
      return originalBatch(stmts);
    };
    try {
      await applyIncomingTableChanges(
        env,
        device,
        SYNC_TABLES.favoriteArtists,
        [favoriteChange({ updatedAt: 1000, deletedAt: 1000 }) as any],
        Date.now()
      );
    } finally {
      env.DB.batch = originalBatch;
    }
    const row = await env.DB.prepare("SELECT updatedAt, deletedAt FROM favorite_artists WHERE groupId = ?")
      .bind(device.groupId)
      .first<{ updatedAt: number; deletedAt: number | null }>();
    expect(row).toEqual({ updatedAt: 2000, deletedAt: null });
  });

  test("progress written between A's progress and favorites reads is still delivered to A", async () => {
    const { tokenA, tokenB } = await pairTwoDevices();
    const deviceB = await deviceRowForToken(tokenB);
    const originalPrepare = env.DB.prepare.bind(env.DB);
    let injected = false;
    (env.DB as any).prepare = (sql: string) => {
      const stmt = originalPrepare(sql);
      if (!sql.startsWith("SELECT * FROM favorite_artists")) return stmt;
      return {
        bind: (...args: unknown[]) => ({
          all: async () => {
            if (!injected) {
              injected = true;
              await originalPrepare("UPDATE seqs SET next = next + 2 WHERE groupId = ?").bind(deviceB.groupId).run();
              const next = (await originalPrepare("SELECT next FROM seqs WHERE groupId = ?")
                .bind(deviceB.groupId)
                .first<{ next: number }>())!.next;
              await originalPrepare(
                `INSERT INTO progress
                   (groupId, queueKey, title, subtitle, artUrl, trackIndex, positionMs, trackTitle,
                    updatedAt, finished, dismissed, artist, deletedAt, seq, lastWriterDeviceId)
                 VALUES (?, 'late', 't', 's', NULL, 0, 0, 't', 5, 0, 0, 'a', NULL, ?, ?)`
              ).bind(deviceB.groupId, next - 2, deviceB.id).run();
              await originalPrepare(
                `INSERT INTO favorite_artists (groupId, artistKey, updatedAt, deletedAt, seq, lastWriterDeviceId)
                 VALUES (?, 'phish', 5, NULL, ?, ?)`
              ).bind(deviceB.groupId, next - 1, deviceB.id).run();
            }
            return stmt.bind(...args).all();
          },
        }),
      } as unknown as D1PreparedStatement;
    };
    let first: { seq: number; changes: { queueKey: string }[] };
    try {
      first = (await (await sync(tokenA, 0, [])).json()) as typeof first;
    } finally {
      env.DB.prepare = originalPrepare;
    }
    const second = (await (await sync(tokenA, first.seq, [])).json()) as typeof first;
    const seen = [...first.changes, ...second.changes].map((c) => c.queueKey);
    expect(seen).toContain("late");
  });
});

// ---------------------------------------------------------------- external sources (#1085)

function externalSourceChange(
  overrides: Partial<Record<string, unknown>> = {}
): Record<string, unknown> {
  return {
    queueKey: `m3u:${"b".repeat(64)}`,
    kind: "m3u",
    value: "https://gist.githubusercontent.com/mkny13/d754cdf26d3e2ab7d3019f00f25ee49c/raw/lilsaintjerry.m3u",
    title: "Lil' Saint Jerry",
    saved: true,
    addedAt: 1000,
    updatedAt: 1000,
    deletedAt: null,
    ...overrides,
  };
}

async function syncExternalSources(
  token: string,
  since: number,
  externalSourceChanges: Record<string, unknown>[] | undefined
) {
  const body: Record<string, unknown> = { since, changes: [] };
  if (externalSourceChanges !== undefined) body.externalSourceChanges = externalSourceChanges;
  return call(
    req("/sync", {
      method: "POST",
      headers: { authorization: `Bearer ${token}` },
      body: JSON.stringify(body),
    })
  );
}

type ExternalSourceWire = {
  queueKey: string;
  kind: string;
  value: string;
  title: string;
  saved: boolean;
  addedAt: number;
  updatedAt: number;
  deletedAt: number | null;
};

describe("external sources (#1085)", () => {
  test("push+pull round trip for m3u: and archive: keys, and tombstone propagates", async () => {
    const { tokenA, tokenB } = await pairTwoDevices();
    const m3uSource = externalSourceChange();
    const archiveSource = externalSourceChange({
      queueKey: "archive:gd1977-05-08.sbd",
      kind: "archive",
      value: "gd1977-05-08.sbd",
      title: "Grateful Dead Live at Barton Hall",
      saved: false,
      addedAt: 1100,
      updatedAt: 1100,
    });

    const push = await syncExternalSources(tokenA, 0, [m3uSource, archiveSource]);
    expect(push.status).toBe(200);

    const pull = (await (await syncExternalSources(tokenB, 0, [])).json()) as {
      externalSourceChanges: ExternalSourceWire[];
    };
    expect(pull.externalSourceChanges).toHaveLength(2);
    expect(pull.externalSourceChanges).toEqual([m3uSource, archiveSource]);

    await syncExternalSources(tokenA, 0, [
      externalSourceChange({
        queueKey: archiveSource.queueKey,
        kind: "archive",
        value: archiveSource.value,
        updatedAt: 2000,
        deletedAt: 2000,
      }),
    ]);
    const after = (await (await syncExternalSources(tokenB, 0, [])).json()) as {
      externalSourceChanges: ExternalSourceWire[];
    };
    expect(after.externalSourceChanges).toHaveLength(2);
    const updatedArchive = after.externalSourceChanges.find(
      (s) => s.queueKey === archiveSource.queueKey
    );
    expect(updatedArchive).toMatchObject({ deletedAt: 2000, updatedAt: 2000 });
  });

  test("an older updatedAt loses last-writer-wins and equal updatedAt ties go to later arrival", async () => {
    const { tokenA, tokenB } = await pairTwoDevices();
    await syncExternalSources(tokenA, 0, [
      externalSourceChange({ updatedAt: 2000, title: "New Title" }),
    ]);
    await syncExternalSources(tokenB, 0, [
      externalSourceChange({ updatedAt: 1500, title: "Stale Title", deletedAt: 1500 }),
    ]);
    const body = (await (await syncExternalSources(tokenA, 0, [])).json()) as {
      externalSourceChanges: ExternalSourceWire[];
    };
    expect(body.externalSourceChanges).toHaveLength(1);
    expect(body.externalSourceChanges[0]).toMatchObject({
      updatedAt: 2000,
      title: "New Title",
      deletedAt: null,
    });

    // Equal updatedAt: later arrival wins (seq tie-break).
    await syncExternalSources(tokenB, 0, [
      externalSourceChange({ updatedAt: 2000, title: "Tie Winner", saved: false }),
    ]);
    const afterTie = (await (await syncExternalSources(tokenA, 0, [])).json()) as {
      externalSourceChanges: ExternalSourceWire[];
    };
    expect(afterTie.externalSourceChanges[0]).toMatchObject({
      updatedAt: 2000,
      title: "Tie Winner",
      saved: false,
    });
  });

  test("a stale tombstone cannot overwrite a newer external source committed after the lookup", async () => {
    const { tokenA } = await pairTwoDevices();
    const device = await deviceRowForToken(tokenA);
    await syncExternalSources(tokenA, 0, [externalSourceChange({ updatedAt: 500 })]);

    const originalBatch = env.DB.batch.bind(env.DB);
    (env.DB as any).batch = async (stmts: D1PreparedStatement[]) => {
      await env.DB.prepare(
        "UPDATE external_sources SET updatedAt = 2000, deletedAt = NULL WHERE groupId = ?"
      )
        .bind(device.groupId)
        .run();
      return originalBatch(stmts);
    };
    try {
      await syncExternalSources(tokenA, 0, [
        externalSourceChange({ updatedAt: 1000, deletedAt: 1000 }),
      ]);
    } finally {
      env.DB.batch = originalBatch;
    }
    const row = await env.DB.prepare(
      "SELECT updatedAt, deletedAt FROM external_sources WHERE groupId = ?"
    )
      .bind(device.groupId)
      .first<{ updatedAt: number; deletedAt: number | null }>();
    expect(row).toEqual({ updatedAt: 2000, deletedAt: null });
  });

  test("a client omitting externalSourceChanges gets no externalSourceChanges, and receives them once upgraded", async () => {
    const { tokenA, tokenB } = await pairTwoDevices();
    await syncExternalSources(tokenA, 0, [externalSourceChange()]);
    await sync(tokenA, 0, [change({ queueKey: "q1" })], [favoriteChange()]);

    // Legacy client omitting externalSourceChanges
    const legacyRes = await sync(tokenB, 0, []);
    expect(legacyRes.status).toBe(200);
    const legacyBody = (await legacyRes.json()) as Record<string, unknown>;
    expect("externalSourceChanges" in legacyBody).toBe(false);
    expect((legacyBody.changes as unknown[]).length).toBe(1);
    expect((legacyBody.favoriteArtistChanges as unknown[]).length).toBe(1);

    // Liked-track-aware client omitting externalSourceChanges still gets no externalSourceChanges
    const likedOnlyRes = await syncLikedTracks(tokenB, 0, []);
    expect(likedOnlyRes.status).toBe(200);
    const likedOnlyBody = (await likedOnlyRes.json()) as Record<string, unknown>;
    expect("externalSourceChanges" in likedOnlyBody).toBe(false);

    // Upgraded client receives the external source even though its since cursor already advanced
    const awareBody = (await (await syncExternalSources(tokenB, 1, [])).json()) as {
      externalSourceChanges: ExternalSourceWire[];
    };
    expect(awareBody.externalSourceChanges).toEqual([externalSourceChange()]);
  });

  test("validation skips kind/prefix mismatches and malformed rows with skippedKeys, and rejects whole-request violations with 400/413", async () => {
    const { tokenA } = await pairTwoDevices();
    const longQueueKey = `m3u:${"x".repeat(510)}`;
    const cases: [Record<string, unknown>, string][] = [
      [externalSourceChange({ kind: "archive" }), String(externalSourceChange().queueKey)],
      [externalSourceChange({ kind: "m3u", queueKey: "archive:id" }), "archive:id"],
      [externalSourceChange({ kind: "relisten" }), String(externalSourceChange().queueKey)],
      [externalSourceChange({ queueKey: "" }), "external_sources[0]"],
      [externalSourceChange({ queueKey: longQueueKey }), longQueueKey],
      [externalSourceChange({ value: "" }), String(externalSourceChange().queueKey)],
      [externalSourceChange({ value: `https://example.com/${"a".repeat(2000)}` }), String(externalSourceChange().queueKey)],
      [externalSourceChange({ saved: 1 }), String(externalSourceChange().queueKey)],
      [externalSourceChange({ addedAt: -1 }), String(externalSourceChange().queueKey)],
      [externalSourceChange({ addedAt: 1.5 }), String(externalSourceChange().queueKey)],
      [externalSourceChange({ updatedAt: -5 }), String(externalSourceChange().queueKey)],
    ];
    for (const [bad, expectedKey] of cases) {
      const res = await syncExternalSources(tokenA, 0, [bad]);
      expect(res.status, expectedKey).toBe(200);
      const body = (await res.json()) as { externalSourceChanges: unknown[]; skippedKeys?: string[] };
      expect(body.externalSourceChanges).toEqual([]);
      expect(body.skippedKeys).toEqual([expectedKey]);
    }

    const nonArray = await call(
      req("/sync", {
        method: "POST",
        headers: { authorization: `Bearer ${tokenA}` },
        body: JSON.stringify({ since: 0, changes: [], externalSourceChanges: "x" }),
      })
    );
    expect(nonArray.status).toBe(400);

    const tooMany = await syncExternalSources(
      tokenA,
      0,
      Array.from({ length: 501 }, () => externalSourceChange())
    );
    expect(tooMany.status).toBe(413);
  });

  test("tombstones older than 180 days are purged from external_sources", async () => {
    const { tokenA } = await pairTwoDevices();
    const device = await deviceRowForToken(tokenA);
    const now = Date.now();
    const old = now - 181 * 24 * 60 * 60 * 1000;
    await syncExternalSources(tokenA, 0, [
      externalSourceChange({ updatedAt: old, deletedAt: old }),
    ]);
    const stats = await purgeOldTombstones(env, now);
    expect(stats.rowsPurged).toBe(1);
    const left = await env.DB.prepare("SELECT COUNT(*) as c FROM external_sources WHERE groupId = ?")
      .bind(device.groupId)
      .first<{ c: number }>();
    expect(left!.c).toBe(0);
  });

  test("external sources require auth and never cross groups", async () => {
    const { tokenA } = await pairTwoDevices();
    await syncExternalSources(tokenA, 0, [externalSourceChange()]);

    const unauth = await call(
      req("/sync", {
        method: "POST",
        body: JSON.stringify({
          since: 0,
          changes: [],
          externalSourceChanges: [externalSourceChange()],
        }),
      })
    );
    expect(unauth.status).toBe(401);

    const other = await pairStart("other-group");
    const otherPull = (await (await syncExternalSources(other.deviceToken, 0, [])).json()) as {
      externalSourceChanges: unknown[];
    };
    expect(otherPull.externalSourceChanges).toEqual([]);

    // The other group writing the same queueKey must not touch group A's row.
    await syncExternalSources(other.deviceToken, 0, [
      externalSourceChange({ updatedAt: 9000, deletedAt: 9000 }),
    ]);
    const aPull = (await (await syncExternalSources(tokenA, 0, [])).json()) as {
      externalSourceChanges: ExternalSourceWire[];
    };
    expect(aPull.externalSourceChanges).toHaveLength(1);
    expect(aPull.externalSourceChanges[0]).toMatchObject({ updatedAt: 1000, deletedAt: null });
  });

  test("an external source written by another device mid-pull does not hide that device's progress", async () => {
    const { tokenA, tokenB } = await pairTwoDevices();
    const deviceB = await deviceRowForToken(tokenB);
    const originalPrepare = env.DB.prepare.bind(env.DB);
    let injected = false;
    (env.DB as any).prepare = (sql: string) => {
      const stmt = originalPrepare(sql);
      if (!sql.startsWith("SELECT * FROM external_sources")) return stmt;
      return {
        bind: (...args: unknown[]) => ({
          all: async () => {
            if (!injected) {
              injected = true;
              await originalPrepare("UPDATE seqs SET next = next + 2 WHERE groupId = ?")
                .bind(deviceB.groupId)
                .run();
              const next = (
                await originalPrepare("SELECT next FROM seqs WHERE groupId = ?")
                  .bind(deviceB.groupId)
                  .first<{ next: number }>()
              )!.next;
              await originalPrepare(
                `INSERT INTO progress
                   (groupId, queueKey, title, subtitle, artUrl, trackIndex, positionMs, trackTitle,
                    updatedAt, finished, dismissed, artist, deletedAt, seq, lastWriterDeviceId)
                 VALUES (?, 'late', 't', 's', NULL, 0, 0, 't', 5, 0, 0, 'a', NULL, ?, ?)`
              )
                .bind(deviceB.groupId, next - 2, deviceB.id)
                .run();
              await originalPrepare(
                `INSERT INTO external_sources
                   (groupId, queueKey, kind, value, title, saved, addedAt, updatedAt, deletedAt, seq, lastWriterDeviceId)
                 VALUES (?, ?, 'm3u', 'https://example.com/a.m3u', 'A', 1, 5, 5, NULL, ?, ?)`
              )
                .bind(deviceB.groupId, `m3u:${"c".repeat(64)}`, next - 1, deviceB.id)
                .run();
            }
            return stmt.bind(...args).all();
          },
        }),
      } as unknown as D1PreparedStatement;
    };
    let first: { seq: number; changes: { queueKey: string }[] };
    try {
      first = (await (await syncExternalSources(tokenA, 0, [])).json()) as typeof first;
    } finally {
      env.DB.prepare = originalPrepare;
    }
    const second = (await (await syncExternalSources(tokenA, first.seq, [])).json()) as typeof first;
    const seen = [...first.changes, ...second.changes].map((c) => c.queueKey);
    expect(seen).toContain("late");
  });
});

// #1160: the seq counter used to be bumped in one round trip and the rows written in the next.
// A pull landing between the two moved its cursor past a row that didn't exist yet, so that
// device never received it. Holding every database call of one push at each point in turn covers
// the gap wherever it is, without depending on how the handler is written.
describe("a pull during another device's push (#1160)", () => {
  function progressRow(queueKey: string, updatedAt: number) {
    return {
      queueKey, title: "t", subtitle: "s", artUrl: null, trackIndex: 0, positionMs: 1,
      trackTitle: "x", updatedAt, finished: false, dismissed: false, artist: "Phish", deletedAt: null,
    };
  }

  function syncRequest(token: string, since: number, changes: unknown[]) {
    return req("/sync", {
      method: "POST",
      headers: { "content-type": "application/json", Authorization: `Bearer ${token}` },
      body: JSON.stringify({ since, changes }),
    });
  }

  /** Runs `interrupt` just before the `at`th database round trip. Returns how many there were. */
  async function pushInterruptedAt(token: string, change: unknown, at: number, interrupt: () => Promise<void>) {
    let trips = 0;
    const before = async () => {
      if (trips++ === at) await interrupt();
    };
    const wrapStatement = (statement: D1PreparedStatement): D1PreparedStatement =>
      new Proxy(statement, {
        get(target, prop) {
          if (prop === "bind") return (...args: unknown[]) => wrapStatement(target.bind(...args));
          if (prop === "raw$") return target;
          const value = Reflect.get(target, prop, target);
          if (typeof value !== "function") return value;
          return async (...args: unknown[]) => {
            await before();
            return value.apply(target, args);
          };
        },
      });
    const db = new Proxy(env.DB, {
      get(target, prop) {
        if (prop === "prepare") return (sql: string) => wrapStatement(target.prepare(sql));
        if (prop === "batch") {
          return async (statements: D1PreparedStatement[]) => {
            await before();
            return target.batch(statements.map((s) => Reflect.get(s, "raw$") as D1PreparedStatement));
          };
        }
        const value = Reflect.get(target, prop, target);
        return typeof value === "function" ? value.bind(target) : value;
      },
    });
    const ctx = createExecutionContext();
    const response = await worker.fetch(syncRequest(token, 0, [change]), { ...env, DB: db }, ctx);
    await waitOnExecutionContext(ctx);
    expect(response.status).toBe(200);
    return trips;
  }

  test("the other device still receives the pushed row, wherever the pull lands", async () => {
    let trips = 1;
    for (let at = 0; at < trips; at++) {
      const { tokenA, tokenB } = await pairTwoDevices();
      const now = Date.now();
      const seen: string[] = [];
      let cursor = 0;
      const syncB = async (changes: unknown[]) => {
        const response = await call(syncRequest(tokenB, cursor, changes));
        expect(response.status).toBe(200);
        const body = (await response.json()) as { seq: number; changes: { queueKey: string }[] };
        cursor = body.seq;
        seen.push(...body.changes.map((c) => c.queueKey));
      };
      trips = await pushInterruptedAt(tokenA, progressRow("show:A", now - 10), at, () =>
        syncB([progressRow("show:B", now - 5)])
      );
      await syncB([]);
      expect(seen, `pull before database call ${at}`).toContain("show:A");
    }
    expect(trips).toBeGreaterThan(3);
  });
});

describe("per-row validation skips invalid rows and returns skippedKeys (#1174)", () => {
  test("omits skippedKeys when all pushed rows are valid", async () => {
    const { tokenA } = await pairTwoDevices();
    const res = await sync(tokenA, 0, [change({ queueKey: "valid-1" })]);
    expect(res.status).toBe(200);
    const body = (await res.json()) as Record<string, unknown>;
    expect("skippedKeys" in body).toBe(false);
  });

  test("progress: pushes one valid and one over-long row, stores valid and returns skippedKeys", async () => {
    const { tokenA, tokenB } = await pairTwoDevices();
    const valid = change({ queueKey: "valid-progress" });
    const overLong = change({ queueKey: "bad-progress", title: "t".repeat(1025) });
    const res = await sync(tokenA, 0, [valid, overLong]);
    expect(res.status).toBe(200);
    const body = (await res.json()) as { changes: { queueKey: string }[]; skippedKeys?: string[] };
    expect(body.changes.map((c) => c.queueKey)).toEqual(["valid-progress"]);
    expect(body.skippedKeys).toEqual(["bad-progress"]);

    const pullB = await sync(tokenB, 0, []);
    const pullBody = (await pullB.json()) as { changes: { queueKey: string }[] };
    expect(pullBody.changes.map((c) => c.queueKey)).toEqual(["valid-progress"]);
  });

  test("favorite_artists: pushes one valid and one over-long row, stores valid and returns skippedKeys", async () => {
    const { tokenA, tokenB } = await pairTwoDevices();
    const overLongKey = "a".repeat(513);
    const res = await sync(tokenA, 0, [], [
      { artistKey: "phish", updatedAt: 1000 },
      { artistKey: overLongKey, updatedAt: 1000 },
    ]);
    expect(res.status).toBe(200);
    const body = (await res.json()) as {
      favoriteArtistChanges: { artistKey: string }[];
      skippedKeys?: string[];
    };
    expect(body.favoriteArtistChanges.map((f) => f.artistKey)).toEqual(["phish"]);
    expect(body.skippedKeys).toEqual([overLongKey]);

    const pullB = await sync(tokenB, 0, [], []);
    const pullBody = (await pullB.json()) as { favoriteArtistChanges: { artistKey: string }[] };
    expect(pullBody.favoriteArtistChanges.map((f) => f.artistKey)).toEqual(["phish"]);
  });

  test("favorite_shows: pushes one valid and one over-long row, stores valid and returns skippedKeys", async () => {
    const { tokenA, tokenB } = await pairTwoDevices();
    const valid = showChange({ artistKey: "phish", date: "2026-11-21", showKey: "phish/2026-11-21" });
    const overLong = showChange({
      artistKey: "billy-strings",
      date: "2026-11-22",
      showKey: "billy-strings/2026-11-22",
      venue: "v".repeat(1025),
    });
    const res = await syncShows(tokenA, 0, [valid, overLong]);
    expect(res.status).toBe(200);
    const body = (await res.json()) as {
      favoriteShowChanges: { showKey: string }[];
      skippedKeys?: string[];
    };
    expect(body.favoriteShowChanges.map((s) => s.showKey)).toEqual(["phish/2026-11-21"]);
    expect(body.skippedKeys).toEqual(["billy-strings/2026-11-22"]);

    const pullB = await syncShows(tokenB, 0, []);
    const pullBody = (await pullB.json()) as { favoriteShowChanges: { showKey: string }[] };
    expect(pullBody.favoriteShowChanges.map((s) => s.showKey)).toEqual(["phish/2026-11-21"]);
  });

  test("liked_tracks: pushes one valid and one over-long row, stores valid and returns skippedKeys", async () => {
    const { tokenA, tokenB } = await pairTwoDevices();
    const valid = likedTrackChange({ trackKey: "relisten-valid" });
    const overLong = likedTrackChange({
      trackKey: "relisten-overlong",
      streamUrl: `https://example.com/${"a".repeat(2000)}`,
    });
    const res = await syncLikedTracks(tokenA, 0, [valid, overLong]);
    expect(res.status).toBe(200);
    const body = (await res.json()) as {
      likedTrackChanges: { trackKey: string }[];
      skippedKeys?: string[];
    };
    expect(body.likedTrackChanges.map((t) => t.trackKey)).toEqual(["relisten-valid"]);
    expect(body.skippedKeys).toEqual(["relisten-overlong"]);

    const pullB = await syncLikedTracks(tokenB, 0, []);
    const pullBody = (await pullB.json()) as { likedTrackChanges: { trackKey: string }[] };
    expect(pullBody.likedTrackChanges.map((t) => t.trackKey)).toEqual(["relisten-valid"]);
  });

  test("external_sources: pushes one valid and one over-long row, stores valid and returns skippedKeys", async () => {
    const { tokenA, tokenB } = await pairTwoDevices();
    const valid = externalSourceChange({ queueKey: "m3u:valid-id" });
    const overLong = externalSourceChange({
      queueKey: "m3u:overlong-id",
      value: `https://example.com/playlist.m3u?sig=${"a".repeat(2000)}`,
    });
    const res = await syncExternalSources(tokenA, 0, [valid, overLong]);
    expect(res.status).toBe(200);
    const body = (await res.json()) as {
      externalSourceChanges: { queueKey: string }[];
      skippedKeys?: string[];
    };
    expect(body.externalSourceChanges.map((e) => e.queueKey)).toEqual(["m3u:valid-id"]);
    expect(body.skippedKeys).toEqual(["m3u:overlong-id"]);

    const pullB = await syncExternalSources(tokenB, 0, []);
    const pullBody = (await pullB.json()) as { externalSourceChanges: { queueKey: string }[] };
    expect(pullBody.externalSourceChanges.map((e) => e.queueKey)).toEqual(["m3u:valid-id"]);
  });
});

describe("sync_contract_v1 wire-contract parity", () => {
  test("POST /sync round-trips all 5 tables, live + tombstone rows, artistName, and skippedKeys", async () => {
    const { tokenA } = await pairTwoDevices();
    const res = await call(
      req("/sync", {
        method: "POST",
        headers: { authorization: `Bearer ${tokenA}` },
        body: JSON.stringify(syncContractFixture.request),
      })
    );
    expect(res.status).toBe(200);
    const body = (await res.json()) as Record<string, unknown>;

    const tableKeys = [
      "changes",
      "favoriteArtistChanges",
      "favoriteShowChanges",
      "likedTrackChanges",
      "externalSourceChanges",
    ] as const;

    // Every request key (other than `since`) must be one of the 5 synced tables.
    expect(Object.keys(syncContractFixture.request).sort()).toEqual(["since", ...tableKeys].sort());

    // Every response key in the contract fixture must be accounted for by POST /sync.
    expect(Object.keys(syncContractFixture.response).sort()).toEqual(
      [...Object.keys(body), "skippedKeys"].sort()
    );
    expect(typeof body.seq).toBe("number");
    expect((body.seq as number) > 0).toBe(true);

    for (const key of tableKeys) {
      expect(body[key]).toEqual(syncContractFixture.request[key]);
      expect(body[key]).toEqual(syncContractFixture.response[key]);
    }

    // Pushing an invalid row triggers skippedKeys matching the contract fixture.
    const badRes = await call(
      req("/sync", {
        method: "POST",
        headers: { authorization: `Bearer ${tokenA}` },
        body: JSON.stringify({
          since: body.seq,
          changes: [],
          externalSourceChanges: [
            {
              ...syncContractFixture.request.externalSourceChanges[0],
              queueKey: "m3u:bad",
              kind: "archive",
            },
          ],
        }),
      })
    );
    expect(badRes.status).toBe(200);
    const badBody = (await badRes.json()) as { skippedKeys?: string[] };
    expect(badBody.skippedKeys).toEqual(syncContractFixture.response.skippedKeys);
  });
});
