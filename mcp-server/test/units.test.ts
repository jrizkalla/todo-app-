import { afterEach, describe, expect, it, vi } from "vitest";
import { webAuthTokenFrom } from "../src/auth";
import {
  ANONYMOUS_DAILY_LIMIT, ANONYMOUS_DAILY_LIMIT_PER_ADDRESS, CloudKitGateway,
  cloudKitURL, constantTimeEqual, isAssetURL, isAuthFailure, rotatedToken,
} from "../src/cloudkit";
import { addDays, dateString, dateTimeString, fromZoned, parseDateInput, startOfDay, startOfWeek } from "../src/dates";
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
