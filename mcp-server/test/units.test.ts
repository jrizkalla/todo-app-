import { afterEach, describe, expect, it, vi } from "vitest";
import { webAuthTokenFrom } from "../src/auth";
import {
  ANONYMOUS_DAILY_LIMIT, ANONYMOUS_DAILY_LIMIT_PER_ADDRESS, CloudKitAuthError, CloudKitGateway, describeSessionEnd,
  cloudKitURL, constantTimeEqual, isAssetURL, isAuthFailure, rotatedToken,
} from "../src/cloudkit";
import { addDays, dateString, dateTimeString, fromZoned, parseDateInput, startOfAnchoredWeek, startOfDay, startOfWeek } from "../src/dates";
import type { Env } from "../src/env";
import { BODY_LIMIT, addressKey, claudeHosts, drawsOnBudget, isForeignMetadataClient, readLimited, refuseForeignClient } from "../src/gate";

const TZ = "America/Denver";

describe("dates", () => {
  it("finds midnight in the zone across DST", () => {
    // 2026-11-01 is the fall-back day in the US.
    const noon = fromZoned(2026, 11, 1, 12, 0, 0, TZ);
    expect(dateTimeString(startOfDay(noon, TZ), TZ)).toBe("2026-11-01T00:00:00-06:00");
    expect(dateTimeString(addDays(noon, 1, TZ), TZ)).toBe("2026-11-02T00:00:00-07:00");
  });

  it("reads a week plan written by a device that starts its weeks on another day", () => {
    const sunday = fromZoned(2026, 12, 27, 0, 0, 0, TZ);
    const monday = fromZoned(2026, 12, 28, 0, 0, 0, TZ);
    for (const anchor of [sunday, monday]) {
      expect(startOfAnchoredWeek(anchor, TZ, true)).toBe(monday);
      expect(startOfAnchoredWeek(anchor, TZ, false)).toBe(sunday);
    }
  });

  it("starts the week on Sunday or Monday", () => {
    const wednesday = fromZoned(2026, 11, 11, 10, 0, 0, TZ);
    expect(dateString(startOfWeek(wednesday, TZ, false), TZ)).toBe("2026-11-08");
    expect(dateString(startOfWeek(wednesday, TZ, true), TZ)).toBe("2026-11-09");
    const sunday = fromZoned(2026, 11, 15, 9, 0, 0, TZ);
    expect(dateString(startOfWeek(sunday, TZ, true), TZ)).toBe("2026-11-09");
  });

  it("parses whole days, local times, and offsets", () => {
    expect(parseDateInput("2026-11-12", "d", TZ)).toEqual({ ms: fromZoned(2026, 11, 12, 0, 0, 0, TZ), hasTime: false });
    expect(parseDateInput("2026-11-12T15:30", "d", TZ)).toEqual({ ms: fromZoned(2026, 11, 12, 15, 30, 0, TZ), hasTime: true });
    expect(parseDateInput("2026-11-12T22:30:00Z", "d", TZ).ms).toBe(Date.UTC(2026, 10, 12, 22, 30));
    expect(parseDateInput("2026-11-12T15:30:00-07:00", "d", TZ).ms).toBe(Date.UTC(2026, 10, 12, 22, 30));
    expect(() => parseDateInput("2026-02-30", "d", TZ)).toThrow();
    expect(() => parseDateInput("tomorrow", "d", TZ)).toThrow();
    expect(() => parseDateInput("2026-11-12T25:00", "d", TZ)).toThrow();
  });
});

describe("CloudKit plumbing", () => {
  const env = { CLOUDKIT_CONTAINER: "iCloud.x", CLOUDKIT_ENVIRONMENT: "development", CLOUDKIT_API_TOKEN: "api" } as Env;

  it("percent-encodes the web auth token", () => {
    const url = cloudKitURL(env, "users/current", "a+b/c==");
    expect(url).toBe("https://api.apple-cloudkit.com/database/1/iCloud.x/development/private/users/current?ckAPIToken=api&ckWebAuthToken=a%2Bb%2Fc%3D%3D");
  });

  it("finds a rotated token in the body or a header", () => {
    expect(rotatedToken(new Headers(), { ckWebAuthToken: "next" })).toBe("next");
    expect(rotatedToken(new Headers(), { ckSession: "next" })).toBe("next");
    expect(rotatedToken(new Headers({ "X-Apple-CloudKit-Web-Auth-Token": "h" }), {})).toBe("h");
    expect(rotatedToken(new Headers({ "Content-Type": "application/json" }), { records: [] })).toBeUndefined();
  });

  it("recognizes an ended session", () => {
    expect(isAuthFailure(421, {})).toBe(true);
    expect(isAuthFailure(200, { serverErrorCode: "AUTHENTICATION_REQUIRED" })).toBe(true);
    expect(isAuthFailure(200, { records: [] })).toBe(false);
  });

  it("reads the callback token without turning + into a space", () => {
    expect(webAuthTokenFrom(new URL("https://x/apple/callback?ckWebAuthToken=ab+c%2Fd%3D"))).toBe("ab+c/d=");
    expect(webAuthTokenFrom(new URL("https://x/apple/callback?other=1"))).toBeUndefined();
  });

  it("compares owners exactly", () => {
    expect(constantTimeEqual("_abc", "_abc")).toBe(true);
    expect(constantTimeEqual("_abc", "_abd")).toBe(false);
    expect(constantTimeEqual("_abc", "_abcd")).toBe(false);
    expect(constantTimeEqual("", "_a")).toBe(false);
  });
});

describe("the gate in front of the OAuth endpoints", () => {
  const env = { ALLOWED_REDIRECT_URIS: "https://claude.ai/api/mcp/auth_callback, https://claude.com/api/mcp/auth_callback" } as Env;
  const chunked = (size: number) =>
    new Request("https://todo.example/mcp", {
      method: "POST",
      // A stream body has no Content-Length, like a chunked upload.
      body: new ReadableStream({
        start(controller) {
          for (let sent = 0; sent < size; sent += 65_536) controller.enqueue(new Uint8Array(Math.min(65_536, size - sent)));
          controller.close();
        },
      }),
      duplex: "half",
    } as RequestInit);

  it("limits a body by what arrives, not by its Content-Length", async () => {
    expect((await readLimited(chunked(BODY_LIMIT)))?.byteLength).toBe(BODY_LIMIT);
    expect(await readLimited(chunked(BODY_LIMIT + 1))).toBeUndefined();
    expect(await readLimited(new Request("https://todo.example/mcp", { method: "POST", body: "{}" }))).toEqual(new TextEncoder().encode("{}"));
  });

  it("fetches client metadata only from Claude's hosts", () => {
    const hosts = claudeHosts(env);
    expect([...hosts].sort()).toEqual(["claude.ai", "claude.com"]);
    expect(isForeignMetadataClient("kSePMk63zoPnceuZ", hosts)).toBe(false);
    expect(isForeignMetadataClient("https://claude.ai/oauth/client.json", hosts)).toBe(false);
    expect(isForeignMetadataClient("https://CLAUDE.AI/oauth/client.json", hosts)).toBe(false);
    expect(isForeignMetadataClient("https://evil.example/client.json", hosts)).toBe(true);
    expect(isForeignMetadataClient(" https://evil.example/client.json", hosts)).toBe(true);
    expect(isForeignMetadataClient("https://claude.ai.evil.example/client.json", hosts)).toBe(true);
    expect(isForeignMetadataClient("https://claude.ai@evil.example/client.json", hosts)).toBe(true);
    expect(isForeignMetadataClient("https://169.254.169.254/latest", hosts)).toBe(true);
  });

  it("finds a foreign client id in the query, a form body, or a Basic header", async () => {
    const evil = "https://evil.example/client.json";
    const refused = async (request: Request) => (await refuseForeignClient(request, new URL(request.url), env))?.status;
    expect(await refused(new Request(`https://todo.example/authorize?client_id=${encodeURIComponent(evil)}`))).toBe(400);
    expect(await refused(new Request(`https://todo.example/authorize?client_id=ok&client_id=${encodeURIComponent(evil)}`))).toBe(400);
    const form = (body: Record<string, string>, headers: Record<string, string> = {}) =>
      new Request("https://todo.example/token", { method: "POST", headers: { "Content-Type": "application/x-www-form-urlencoded", ...headers }, body: new URLSearchParams(body) });
    expect(await refused(form({ grant_type: "refresh_token", client_id: evil }))).toBe(400);
    expect(await refused(form({ grant_type: "refresh_token", client_id: evil }, { "Content-Type": "text/plain" }))).toBe(400);
    expect(await refused(form({ grant_type: "refresh_token" }, { Authorization: `Basic ${btoa(`${encodeURIComponent(evil)}:x`)}` }))).toBe(400);
    expect(await refused(form({ client_assertion: "a.b.c", client_assertion_type: "x" }))).toBe(400);
    expect(await refused(form({ grant_type: "refresh_token", client_id: "kSePMk63zoPnceuZ" }))).toBeUndefined();
    expect(await refused(new Request("https://todo.example/authorize?client_id=https%3A%2F%2Fclaude.ai%2Fclient.json"))).toBeUndefined();

    // The body is still there for the library to read.
    const kept = form({ grant_type: "refresh_token", client_id: "abc" });
    await refuseForeignClient(kept, new URL(kept.url), env);
    expect(await kept.text()).toBe("grant_type=refresh_token&client_id=abc");
  });

  it("counts an IPv6 /64 as one address", () => {
    expect(addressKey("203.0.113.7")).toBe("203.0.113.7");
    expect(addressKey("2001:db8:12:3400:1:2:3:4")).toBe("2001:db8:12:3400::/64");
    expect(addressKey("2001:DB8:12:3400::9")).toBe("2001:db8:12:3400::/64");
    expect(addressKey("2001:db8::1")).toBe("2001:db8:0:0::/64");
    expect(addressKey("::1")).toBe("0:0:0:0::/64");
    expect(addressKey(null)).toBe("unknown");
  });

  it("budgets only the requests that write for strangers", () => {
    expect(drawsOnBudget("POST", "/register")).toBe(true);
    expect(drawsOnBudget("GET", "/authorize")).toBe(true);
    expect(drawsOnBudget("POST", "/authorize")).toBe(true);
    expect(drawsOnBudget("OPTIONS", "/register")).toBe(false);
    expect(drawsOnBudget("POST", "/token")).toBe(false);
    expect(drawsOnBudget("GET", "/apple/callback")).toBe(false);
  });
});

describe("the anonymous budget", () => {
  const fresh = () => {
    const stored = new Map<string, unknown>();
    const storage = { get: async (key: string) => stored.get(key), put: async (key: string, value: unknown) => void stored.set(key, structuredClone(value)) };
    return { stored, make: () => new CloudKitGateway({ storage } as never, {} as Env) };
  };
  afterEach(() => vi.useRealTimers());

  it("caps one address, then everyone, and starts again the next day", async () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date("2026-11-13T12:00:00Z"));
    const { make } = fresh();
    let object = make();
    for (let i = 0; i < ANONYMOUS_DAILY_LIMIT_PER_ADDRESS; i++) expect(await object.admitAnonymous("203.0.113.7")).toBe("ok");
    expect(await object.admitAnonymous("203.0.113.7")).toBe("limited");
    expect(await object.admitAnonymous("203.0.113.8")).toBe("ok");

    // The count survives the object being evicted and rebuilt.
    object = make();
    expect(await object.admitAnonymous("203.0.113.7")).toBe("limited");

    for (let i = ANONYMOUS_DAILY_LIMIT_PER_ADDRESS + 1; i < ANONYMOUS_DAILY_LIMIT; i++) expect(await object.admitAnonymous(`198.51.100.${i}`)).toBe("ok");
    expect(await object.admitAnonymous("192.0.2.1")).toBe("spent");

    vi.setSystemTime(new Date("2026-11-14T00:00:01Z"));
    expect(await object.admitAnonymous("203.0.113.7")).toBe("ok");
  });
});

describe("a session's end", () => {
  afterEach(() => { vi.useRealTimers(); vi.unstubAllGlobals(); });

  it("is recorded with what Apple said, and told to the next caller", async () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date("2026-11-13T12:00:00Z"));
    const stored = new Map<string, unknown>();
    const storage = {
      get: async (key: string) => stored.get(key),
      put: async (key: string, value: unknown) => void stored.set(key, structuredClone(value)),
      delete: async (key: string) => stored.delete(key),
    };
    const env = { CLOUDKIT_API_URL: "http://apple.test", CLOUDKIT_CONTAINER: "c", CLOUDKIT_ENVIRONMENT: "development", CLOUDKIT_API_TOKEN: "k" } as Env;
    const object = new CloudKitGateway({ storage } as never, env);

    let live = true;
    let issued = 0;
    vi.stubGlobal("fetch", async () =>
      live
        ? Response.json({ userRecordName: "_owner" }, { headers: { "X-Apple-CloudKit-Web-Auth-Token": `t${++issued}` } })
        : Response.json({ serverErrorCode: "AUTHENTICATION_REQUIRED", reason: "request needs authorization" }, { status: 421 }));

    expect((await object.verifyAndAdopt("t0", "_owner")).adopted).toBe(true);
    vi.setSystemTime(new Date("2026-11-13T12:10:00Z"));
    expect((await object.call({ method: "GET", path: "users/current" })).ok).toBe(true);
    expect(stored.get("webAuthToken")).toBe("t2");

    live = false;
    vi.setSystemTime(new Date("2026-11-13T12:40:00Z"));
    const refused = await object.call({ method: "POST", path: "changes/zone", body: {} });
    expect(refused.authRequired).toBe(true);
    expect(stored.has("webAuthToken")).toBe(false);
    const line = describeSessionEnd(refused.ended!);
    expect(line).toContain("HTTP 421 AUTHENTICATION_REQUIRED (request needs authorization) to changes/zone");
    expect(line).toContain("40 min after sign-in and 30 min after the last request that worked");
    expect(line).toContain("2 requests had worked, 2 of them returning a new token");
    expect(JSON.stringify(refused.ended)).not.toMatch(/t[0-9]/);

    // With no token left, later calls still say how it ended.
    const later = await object.call({ method: "GET", path: "users/current" });
    expect(new CloudKitAuthError(later.ended).message).toContain("How it ended: Apple answered HTTP 421");

    expect(refused.ended!.signInTokenRefused).toBe(true);

    // Signing in again clears it.
    live = true;
    await object.verifyAndAdopt("t9", "_owner");
    expect(stored.has("sessionEnded")).toBe(false);
  });

  it("is avoided when the token from sign-in still works", async () => {
    const stored = new Map<string, unknown>();
    const storage = {
      get: async (key: string) => stored.get(key),
      put: async (key: string, value: unknown) => void stored.set(key, structuredClone(value)),
      delete: async (key: string) => stored.delete(key),
    };
    const env = { CLOUDKIT_API_URL: "http://apple.test", CLOUDKIT_CONTAINER: "c", CLOUDKIT_ENVIRONMENT: "development", CLOUDKIT_API_TOKEN: "k" } as Env;
    const object = new CloudKitGateway({ storage } as never, env);

    // Apple as it behaved: replacement tokens stop working, the first does not.
    let replacementsWork = true;
    let issued = 0;
    const sent: string[] = [];
    vi.stubGlobal("fetch", async (url: string) => {
      const token = new URL(url).searchParams.get("ckWebAuthToken")!;
      sent.push(token);
      return token === "first" || replacementsWork
        ? Response.json({ userRecordName: "_owner" }, { headers: { "X-Apple-CloudKit-Web-Auth-Token": `r${++issued}` } })
        : Response.json({ serverErrorCode: "AUTHENTICATION_REQUIRED" }, { status: 421 });
    });

    await object.verifyAndAdopt("first", "_owner");
    replacementsWork = false;
    await object.keepAlive();
    expect(sent).toEqual(["first", "r1", "first"]);
    expect(stored.get("webAuthToken")).toBe("r2");
    expect(stored.has("sessionEnded")).toBe(false);
    expect((stored.get("session") as { recoveries: number; calls: number }).recoveries).toBe(1);

    // With no session there is nothing to keep alive.
    stored.delete("webAuthToken");
    await object.keepAlive();
    expect(sent).toHaveLength(3);
  });
});

describe("asset downloads", () => {
  it("come only from iCloud's asset hosts", () => {
    expect(isAssetURL("https://cvws.icloud-content.com/B/abc/${f}?o=1&v=1")).toBe(true);
    expect(isAssetURL("https://cvws.icloud-content.com.cn/B/abc")).toBe(true);
    expect(isAssetURL("http://cvws.icloud-content.com/B/abc")).toBe(false);
    expect(isAssetURL("https://icloud-content.com.evil.example/B/abc")).toBe(false);
    expect(isAssetURL("https://evilicloud-content.com/B/abc")).toBe(false);
    expect(isAssetURL("https://cvws.icloud-content.com@evil.example/B")).toBe(false);
    expect(isAssetURL("http://localhost:8788/__operations")).toBe(false);
    expect(isAssetURL("not a url")).toBe(false);
  });
});
