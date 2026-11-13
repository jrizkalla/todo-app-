import { describe, expect, it } from "vitest";
import { webAuthTokenFrom } from "../src/auth";
import { cloudKitURL, constantTimeEqual, isAuthFailure, rotatedToken } from "../src/cloudkit";
import { addDays, dateString, dateTimeString, fromZoned, parseDateInput, startOfDay, startOfWeek } from "../src/dates";
import type { Env } from "../src/env";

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
