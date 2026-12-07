import { env, createExecutionContext, waitOnExecutionContext } from "cloudflare:test";
import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import worker from "../src/index";
import type { Env } from "../src/types";
import schemaSql from "../schema.sql?raw";

const TABLES = ["favorite_artists", "progress", "pairings", "devices", "seqs", "groups"];

async function applySchema(): Promise<void> {
  const statements = schemaSql
    .split("\n")
    .filter((line) => !line.trim().startsWith("--"))
    .join(" ")
    .split(";")
    .map((s) => s.trim())
    .filter(Boolean);
  for (const statement of statements) await env.DB.exec(statement);
}

beforeEach(async () => {
  for (const table of TABLES) await env.DB.exec(`DROP TABLE IF EXISTS ${table}`);
  await applySchema();
});

afterEach(() => vi.restoreAllMocks());

const testEnv = { ...env, GITHUB_TOKEN: "ghp_test_token" } as Env;

async function call(request: Request, e: Env = testEnv): Promise<Response> {
  const ctx = createExecutionContext();
  const response = await worker.fetch(request, e, ctx);
  await waitOnExecutionContext(ctx);
  return response;
}

function report(overrides: Record<string, unknown> = {}) {
  return {
    title: "Search is broken",
    description: "Typing in search shows nothing.",
    platform: "macOS",
    appVersion: "0.91",
    device: "Mac15,6",
    osVersion: "15.1",
    screen: "Home",
    channel: "Beta",
    diagnosticsSummary: "last sync result: ok",
    diagnosticsTail: "line1\nline2",
    ...overrides,
  };
}

function post(body: unknown, ip = crypto.randomUUID(), headers: Record<string, string> = {}): Request {
  return new Request("https://sync.test/feedback", {
    method: "POST",
    headers: { "content-type": "application/json", "CF-Connecting-IP": ip, ...headers },
    body: typeof body === "string" ? body : JSON.stringify(body),
  });
}

/** Replaces outbound fetch (the GitHub API) and records what the Worker sent. */
function mockGitHub(status = 201, payload: unknown = { number: 123, html_url: "https://github.com/mkny13/couch-tour/issues/123" }) {
  return vi.spyOn(globalThis, "fetch").mockImplementation(
    async () => new Response(JSON.stringify(payload), { status, headers: { "content-type": "application/json" } })
  );
}

/** Pairs a fresh sync group through the Worker and returns its device token and group id. */
async function pairedDevice(): Promise<{ token: string; groupId: string }> {
  const res = await call(
    new Request("https://sync.test/pair/start", {
      method: "POST",
      headers: { "content-type": "application/json", "CF-Connecting-IP": crypto.randomUUID() },
      body: JSON.stringify({ deviceName: "phone", platform: "android" }),
    })
  );
  const { deviceToken, deviceId } = (await res.json()) as { deviceToken: string; deviceId: string };
  const row = await env.DB.prepare("SELECT groupId FROM devices WHERE id = ?").bind(deviceId).first<{ groupId: string }>();
  return { token: deviceToken, groupId: row!.groupId };
}

describe("POST /feedback", () => {
  test("files an issue on GitHub with the bot token and returns its number and url", async () => {
    const gh = mockGitHub();
    const res = await call(post(report()));
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ number: 123, url: "https://github.com/mkny13/couch-tour/issues/123" });

    expect(gh).toHaveBeenCalledTimes(1);
    const [url, init] = gh.mock.calls[0] as [string, RequestInit];
    expect(url).toBe("https://api.github.com/repos/mkny13/couch-tour/issues");
    expect((init.headers as Record<string, string>).Authorization).toBe("Bearer ghp_test_token");
    const issue = JSON.parse(init.body as string);
    expect(issue.title).toBe("Search is broken");
    expect(issue.labels).toEqual(["type:bug"]);
    // Matches the bug_report.md template headings.
    expect(issue.body).toContain("**Describe the bug**\nTyping in search shows nothing.");
    expect(issue.body).toContain("- Platform: macOS");
    expect(issue.body).toContain("- App version: 0.91");
    expect(issue.body).toContain("- Device / model: Mac15,6");
    expect(issue.body).toContain("- OS version: 15.1");
    expect(issue.body).toContain("last sync result: ok");
    expect(issue.body).toContain("line1\nline2");
    expect(issue.body).toContain("**Escape cause**");
    expect(issue.body).toContain("**Check that now catches it**");
  });

  test("accepts reports from a device that is not signed in to sync", async () => {
    mockGitHub();
    const res = await call(post(report()));
    expect(res.status).toBe(200);
  });

  test("rejects an oversized payload with 413 and never calls GitHub", async () => {
    const gh = mockGitHub();
    const res = await call(post(report({ diagnosticsTail: "x".repeat(200 * 1024) })));
    expect(res.status).toBe(413);
    expect(gh).not.toHaveBeenCalled();
  });

  test("rejects an oversized title or description with 400", async () => {
    const gh = mockGitHub();
    expect((await call(post(report({ title: "t".repeat(500) })))).status).toBe(400);
    expect((await call(post(report({ description: "d".repeat(20000) })))).status).toBe(400);
    expect(gh).not.toHaveBeenCalled();
  });

  test("rejects missing title/description and bad JSON", async () => {
    const gh = mockGitHub();
    expect((await call(post(report({ title: "  " })))).status).toBe(400);
    expect((await call(post(report({ description: undefined })))).status).toBe(400);
    expect((await call(post("not json"))).status).toBe(400);
    expect(gh).not.toHaveBeenCalled();
  });

  test("rate limits repeated reports from one caller with 429", async () => {
    const gh = mockGitHub();
    const ip = "203.0.113.9";
    const statuses: number[] = [];
    for (let i = 0; i < 6; i++) statuses.push((await call(post(report(), ip))).status);
    expect(statuses.slice(0, 3)).toEqual([200, 200, 200]);
    expect(statuses).toContain(429);
    expect(gh.mock.calls.length).toBeLessThan(6);
  });

  test("does not rate limit a different caller", async () => {
    mockGitHub();
    const ip = "203.0.113.10";
    for (let i = 0; i < 6; i++) await call(post(report(), ip));
    expect((await call(post(report(), "198.51.100.1"))).status).toBe(200);
  });

  test("returns 502 when GitHub refuses, without leaking the token or upstream body", async () => {
    mockGitHub(403, { message: "Resource not accessible secret-detail" });
    const res = await call(post(report()));
    expect(res.status).toBe(502);
    const text = await res.text();
    expect(text).not.toContain("ghp_test_token");
    expect(text).not.toContain("secret-detail");
  });

  test("returns 503 when the Worker has no GitHub token configured", async () => {
    const gh = mockGitHub();
    const res = await call(post(report()), { ...env } as Env);
    expect(res.status).toBe(503);
    expect(gh).not.toHaveBeenCalled();
  });

  test("a caller cannot inject labels or choose the repo", async () => {
    const gh = mockGitHub();
    await call(post(report({ labels: ["mahler"], repo: "evil/repo" })));
    const [url, init] = gh.mock.calls[0] as [string, RequestInit];
    expect(url).toContain("/repos/mkny13/couch-tour/");
    expect(JSON.parse(init.body as string).labels).toEqual(["type:bug"]);
  });
  test("labels a report from an owner sync group in-app:owner, never mahler", async () => {
    const { token, groupId } = await pairedDevice();
    const gh = mockGitHub();
    const e = { ...testEnv, FEEDBACK_OWNER_GROUPS: `other-group, ${groupId}` } as Env;
    expect((await call(post(report(), undefined, { Authorization: `Bearer ${token}` }), e)).status).toBe(200);
    const labels = JSON.parse((gh.mock.calls[0] as [string, RequestInit])[1].body as string).labels;
    expect(labels).toEqual(["type:bug", "in-app:owner"]);
  });

  test("a signed-in device outside the owner groups gets only type:bug", async () => {
    const { token } = await pairedDevice();
    const gh = mockGitHub();
    const e = { ...testEnv, FEEDBACK_OWNER_GROUPS: "some-other-group" } as Env;
    await call(post(report(), undefined, { Authorization: `Bearer ${token}` }), e);
    expect(JSON.parse((gh.mock.calls[0] as [string, RequestInit])[1].body as string).labels).toEqual(["type:bug"]);
  });

  test("with no owner groups configured, even a signed-in device gets only type:bug", async () => {
    const { token } = await pairedDevice();
    const gh = mockGitHub();
    await call(post(report(), undefined, { Authorization: `Bearer ${token}` }));
    expect(JSON.parse((gh.mock.calls[0] as [string, RequestInit])[1].body as string).labels).toEqual(["type:bug"]);
  });

  test("an unsigned report cannot claim owner status, even with an empty-ish allowlist", async () => {
    const gh = mockGitHub();
    const e = { ...testEnv, FEEDBACK_OWNER_GROUPS: " , " } as Env;
    await call(post(report({ groupId: "x" }), undefined, { Authorization: "Bearer not-a-real-token" }), e);
    expect(JSON.parse((gh.mock.calls[0] as [string, RequestInit])[1].body as string).labels).toEqual(["type:bug"]);
  });
});
